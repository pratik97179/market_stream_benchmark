//! Rust market-data engine, loaded by the app through Dart FFI.
//!
//! It does the feed worker's job in Rust: decode each Protobuf frame and fold
//! it into latest-per-instrument state, then pack a delta for the UI. The
//! delta layout is the one `SahiDelta` documents in
//! `lib/features/sahi/data/sahi_delta.dart`; the Dart store reads both
//! engines' deltas the same way.

mod proto;

use std::collections::HashMap;

use prost::Message;
use proto::{DepthLevel, ServerMessage, server_message::Payload};

/// Version of the FFI surface. Bump it whenever an exported function or the
/// delta layout changes, so the Dart side can tell which engine build it
/// loaded.
#[unsafe(no_mangle)]
pub extern "C" fn sahi_engine_abi_version() -> u32 {
    3
}

// Delta layout, mirrored from SahiDelta.
const H_TICKS: usize = 0;
const H_PAYLOAD_BYTES: usize = 1;
const H_WORKER_BUSY_MICROS: usize = 2;
const H_OLDEST_RECEIVE_MICROS: usize = 3;
const H_RECORDS: usize = 4;
const H_DECODE_SAMPLES: usize = 5;
const H_CHART_TICKS: usize = 6;
const H_DECODE_ERRORS: usize = 7;
const H_STREAM_ERRORS: usize = 8;
const HEADER_LENGTH: usize = 9;
const RECORD_FIXED: usize = 13;

const FLAG_LAST_TRADE_TIME: i64 = 1;
const FLAG_QUOTE: i64 = 2;
const FLAG_DEPTH: i64 = 4;
const FLAG_OPEN_INTEREST: i64 = 8;
const FLAG_PREV_OPEN_INTEREST: i64 = 16;

const MAX_LEVELS: usize = 20;

/// Latest values per instrument, kept between deltas.
struct Slot {
    id: i64,
    flags: i64,
    ltp: i64,
    last_trade_time: i64,
    volume: i64,
    dpr_upper: i64,
    dpr_lower: i64,
    open_interest: i64,
    prev_open_interest: i64,
    total_buy_qty: i64,
    total_sell_qty: i64,
    buy_levels: usize,
    sell_levels: usize,
    /// 20 buy + 20 sell levels × (price, qty, orders).
    book: Option<Box<[i64; MAX_LEVELS * 6]>>,
    changed: bool,
}

impl Slot {
    fn new(id: i64) -> Self {
        Slot {
            id,
            flags: 0,
            ltp: 0,
            last_trade_time: 0,
            volume: 0,
            dpr_upper: 0,
            dpr_lower: 0,
            open_interest: 0,
            prev_open_interest: 0,
            total_buy_qty: 0,
            total_sell_qty: 0,
            buy_levels: 0,
            sell_levels: 0,
            book: None,
            changed: false,
        }
    }
}

/// Decoder plus coalescer: the Rust twin of Dart's `SahiCoalescer`.
pub struct Engine {
    chart_instrument_id: i64,
    index: HashMap<i64, usize>,
    slots: Vec<Slot>,
    changed: Vec<usize>,

    // Stats since the last delta.
    ticks: i64,
    payload_bytes: i64,
    worker_busy_micros: i64,
    oldest_receive_micros: i64,
    decode_errors: i64,
    stream_errors: i64,
    decode_samples: Vec<i64>,
    chart_ticks: Vec<i64>,

    /// Frame bytes, written by Dart before [Engine::decode].
    input: Vec<u8>,
    /// Last decoded frame, waiting for [Engine::apply].
    pending: Option<ServerMessage>,
    /// Last packed delta, read by Dart until the next take.
    out: Vec<i64>,
}

impl Engine {
    pub fn new(chart_instrument_id: i64) -> Self {
        Engine {
            chart_instrument_id,
            index: HashMap::new(),
            slots: Vec::new(),
            changed: Vec::new(),
            ticks: 0,
            payload_bytes: 0,
            worker_busy_micros: 0,
            oldest_receive_micros: 0,
            decode_errors: 0,
            stream_errors: 0,
            decode_samples: Vec::new(),
            chart_ticks: Vec::new(),
            input: Vec::new(),
            pending: None,
            out: Vec::new(),
        }
    }

    /// Decodes `bytes`; on success keeps the message for [Engine::apply].
    pub fn decode(&mut self, bytes: &[u8]) -> bool {
        match ServerMessage::decode(bytes) {
            Ok(message) => {
                self.pending = Some(message);
                true
            }
            Err(_) => {
                self.pending = None;
                false
            }
        }
    }

    /// Folds the decoded message into the latest values, like
    /// `SahiCoalescer.add`.
    pub fn apply(&mut self, payload_bytes: i64, decode_micros: i64, receive_micros: i64) {
        let Some(message) = self.pending.take() else {
            return;
        };
        match message.payload {
            Some(Payload::LtpTick(t)) => {
                let s = self.slot(t.instrument_id);
                let slot = &mut self.slots[s];
                slot.ltp = t.last_trade_price;
                let flags = match t.last_trade_time {
                    Some(time) => {
                        slot.last_trade_time = time;
                        FLAG_LAST_TRADE_TIME
                    }
                    None => 0,
                };
                // Keep quote fields; LTP ticks only refresh the price. A book
                // comes only with depth ticks, so an LTP tick ends depth mode.
                slot.flags = (slot.flags & !(FLAG_LAST_TRADE_TIME | FLAG_DEPTH)) | flags;
                let time = slot.last_trade_time;
                self.touch(s, t.last_trade_price, time);
            }
            Some(Payload::QuoteTick(t)) => {
                let s = self.slot(t.instrument_id);
                let slot = &mut self.slots[s];
                slot.ltp = t.last_trade_price;
                slot.volume = t.volume_today;
                slot.dpr_upper = t.dpr_upper;
                slot.dpr_lower = t.dpr_lower;
                // A quote tick ends depth mode: the old book is not sent on.
                let mut f = FLAG_QUOTE;
                if let Some(time) = t.last_trade_time {
                    slot.last_trade_time = time;
                    f |= FLAG_LAST_TRADE_TIME;
                }
                if let Some(oi) = t.open_interest {
                    slot.open_interest = oi;
                    f |= FLAG_OPEN_INTEREST;
                }
                if let Some(oi) = t.prev_open_interest {
                    slot.prev_open_interest = oi;
                    f |= FLAG_PREV_OPEN_INTEREST;
                }
                slot.flags = f;
                let (ltp, time) = (slot.ltp, slot.last_trade_time);
                self.touch(s, ltp, time);
            }
            Some(Payload::DepthTick(t)) => {
                let s = self.slot(t.instrument_id);
                let slot = &mut self.slots[s];
                slot.ltp = t.last_trade_price;
                slot.volume = t.volume_today;
                slot.dpr_upper = t.dpr_upper;
                slot.dpr_lower = t.dpr_lower;
                slot.total_buy_qty = t.total_buy_qty;
                slot.total_sell_qty = t.total_sell_qty;
                let mut f = FLAG_QUOTE | FLAG_DEPTH;
                if let Some(time) = t.last_trade_time {
                    slot.last_trade_time = time;
                    f |= FLAG_LAST_TRADE_TIME;
                }
                if let Some(oi) = t.open_interest {
                    slot.open_interest = oi;
                    f |= FLAG_OPEN_INTEREST;
                }
                if let Some(oi) = t.prev_open_interest {
                    slot.prev_open_interest = oi;
                    f |= FLAG_PREV_OPEN_INTEREST;
                }
                slot.flags = f;
                let book = slot.book.get_or_insert_with(|| Box::new([0; MAX_LEVELS * 6]));
                slot.buy_levels = copy_levels(&t.best_buys, &mut book[..], 0);
                slot.sell_levels = copy_levels(&t.best_sells, &mut book[..], MAX_LEVELS * 3);
                let (ltp, time) = (slot.ltp, slot.last_trade_time);
                self.touch(s, ltp, time);
            }
            Some(Payload::Error(_)) => {
                self.stream_errors += 1;
                return;
            }
            Some(Payload::Ack(_)) | None => return,
        }

        if self.ticks == 0 {
            self.oldest_receive_micros = receive_micros;
        }
        self.ticks += 1;
        self.payload_bytes += payload_bytes;
        self.decode_samples.push(decode_micros);
    }

    pub fn record_error(&mut self) {
        self.decode_errors += 1;
    }

    pub fn add_busy(&mut self, micros: i64) {
        self.worker_busy_micros += micros;
    }

    pub fn has_pending(&self) -> bool {
        self.ticks > 0
            || self.decode_errors > 0
            || self.stream_errors > 0
            || !self.changed.is_empty()
    }

    fn slot(&mut self, id: i64) -> usize {
        if let Some(&s) = self.index.get(&id) {
            return s;
        }
        let s = self.slots.len();
        self.slots.push(Slot::new(id));
        self.index.insert(id, s);
        s
    }

    fn touch(&mut self, s: usize, price: i64, time: i64) {
        let slot = &mut self.slots[s];
        if !slot.changed {
            slot.changed = true;
            self.changed.push(s);
        }
        if slot.id == self.chart_instrument_id && slot.flags & FLAG_LAST_TRADE_TIME != 0 {
            self.chart_ticks.push(price);
            self.chart_ticks.push(time);
        }
    }

    /// Packs everything since the last call into [Engine::out] and resets
    /// the stats, like `SahiCoalescer.takeDelta`.
    pub fn take_delta(&mut self) -> &[i64] {
        let out = &mut self.out;
        out.clear();
        out.resize(HEADER_LENGTH, 0);
        out[H_TICKS] = self.ticks;
        out[H_PAYLOAD_BYTES] = self.payload_bytes;
        out[H_WORKER_BUSY_MICROS] = self.worker_busy_micros;
        out[H_OLDEST_RECEIVE_MICROS] = self.oldest_receive_micros;
        out[H_RECORDS] = self.changed.len() as i64;
        out[H_DECODE_SAMPLES] = self.decode_samples.len() as i64;
        out[H_CHART_TICKS] = (self.chart_ticks.len() / 2) as i64;
        out[H_DECODE_ERRORS] = self.decode_errors;
        out[H_STREAM_ERRORS] = self.stream_errors;
        out.extend_from_slice(&self.decode_samples);
        out.extend_from_slice(&self.chart_ticks);

        for &s in &self.changed {
            let slot = &mut self.slots[s];
            let depth = slot.flags & FLAG_DEPTH != 0;
            out.reserve(RECORD_FIXED);
            out.extend_from_slice(&[
                slot.id,
                slot.flags,
                slot.ltp,
                slot.last_trade_time,
                slot.volume,
                slot.dpr_upper,
                slot.dpr_lower,
                slot.open_interest,
                slot.prev_open_interest,
                slot.total_buy_qty,
                slot.total_sell_qty,
                if depth { slot.buy_levels as i64 } else { 0 },
                if depth { slot.sell_levels as i64 } else { 0 },
            ]);
            if depth {
                let book = slot.book.as_ref().expect("depth slot has a book");
                out.extend_from_slice(&book[..slot.buy_levels * 3]);
                let sells = MAX_LEVELS * 3;
                out.extend_from_slice(&book[sells..sells + slot.sell_levels * 3]);
            }
            slot.changed = false;
        }

        self.changed.clear();
        self.decode_samples.clear();
        self.chart_ticks.clear();
        self.ticks = 0;
        self.payload_bytes = 0;
        self.worker_busy_micros = 0;
        self.decode_errors = 0;
        self.stream_errors = 0;
        &self.out
    }
}

fn copy_levels(levels: &[DepthLevel], book: &mut [i64], base: usize) -> usize {
    let n = levels.len().min(MAX_LEVELS);
    for (i, level) in levels.iter().take(n).enumerate() {
        let o = base + i * 3;
        book[o] = level.price;
        book[o + 1] = level.qty;
        book[o + 2] = level.num_orders;
    }
    n
}

// ---- FFI surface -----------------------------------------------------------
//
// One engine per feed worker, used from that worker's thread only. Every
// function takes the pointer `sahi_engine_new` returned; passing anything
// else, or using it after `sahi_engine_free`, is undefined behaviour.

#[unsafe(no_mangle)]
pub extern "C" fn sahi_engine_new(chart_instrument_id: i64) -> *mut Engine {
    Box::into_raw(Box::new(Engine::new(chart_instrument_id)))
}

/// # Safety
/// `engine` must come from `sahi_engine_new` and not be used afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_free(engine: *mut Engine) {
    if !engine.is_null() {
        drop(unsafe { Box::from_raw(engine) });
    }
}

/// Returns a buffer of `len` bytes for Dart to write the next frame into.
/// Valid until the next call on this engine.
///
/// # Safety
/// `engine` must be a live pointer from `sahi_engine_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_input(engine: *mut Engine, len: usize) -> *mut u8 {
    let engine = unsafe { &mut *engine };
    engine.input.resize(len, 0);
    engine.input.as_mut_ptr()
}

/// Decodes the `len` bytes written to the input buffer. Returns 1 on
/// success, 0 when the bytes are not a valid `ServerMessage`.
///
/// # Safety
/// `engine` must be a live pointer from `sahi_engine_new`, and `len` at most
/// the length last passed to `sahi_engine_input`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_decode(engine: *mut Engine, len: usize) -> u8 {
    let engine = unsafe { &mut *engine };
    let input = std::mem::take(&mut engine.input);
    let ok = engine.decode(&input[..len.min(input.len())]);
    engine.input = input;
    ok as u8
}

/// # Safety
/// `engine` must be a live pointer from `sahi_engine_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_apply(
    engine: *mut Engine,
    payload_bytes: i64,
    decode_micros: i64,
    receive_micros: i64,
) {
    unsafe { &mut *engine }.apply(payload_bytes, decode_micros, receive_micros);
}

/// # Safety
/// `engine` must be a live pointer from `sahi_engine_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_record_error(engine: *mut Engine) {
    unsafe { &mut *engine }.record_error();
}

/// # Safety
/// `engine` must be a live pointer from `sahi_engine_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_add_busy(engine: *mut Engine, micros: i64) {
    unsafe { &mut *engine }.add_busy(micros);
}

/// # Safety
/// `engine` must be a live pointer from `sahi_engine_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_has_pending(engine: *mut Engine) -> u8 {
    unsafe { &*engine }.has_pending() as u8
}

/// Packs a delta and returns its length in values; read them with
/// `sahi_engine_delta`.
///
/// # Safety
/// `engine` must be a live pointer from `sahi_engine_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_take_delta(engine: *mut Engine) -> usize {
    unsafe { &mut *engine }.take_delta().len()
}

/// The values packed by the last `sahi_engine_take_delta`, valid until the
/// next call on this engine.
///
/// # Safety
/// `engine` must be a live pointer from `sahi_engine_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sahi_engine_delta(engine: *mut Engine) -> *const i64 {
    unsafe { &*engine }.out.as_ptr()
}

#[cfg(test)]
mod tests {
    use super::*;
    use proto::{DepthTick, LtpTick, QuoteTick, StreamError};

    fn feed(engine: &mut Engine, payload: Payload) {
        let bytes = ServerMessage { payload: Some(payload) }.encode_to_vec();
        assert!(engine.decode(&bytes));
        engine.apply(bytes.len() as i64, 3, 100);
    }

    #[test]
    fn packs_ticks_records_and_book_like_the_dart_coalescer() {
        let mut e = Engine::new(7);
        feed(&mut e, Payload::LtpTick(LtpTick { instrument_id: 7, last_trade_price: 100, last_trade_time: Some(9), ..Default::default() }));
        feed(&mut e, Payload::DepthTick(DepthTick {
            instrument_id: 8,
            last_trade_price: 50,
            open_interest: Some(4),
            best_buys: vec![DepthLevel { price: 49, qty: 10, num_orders: 2 }],
            best_sells: vec![DepthLevel { price: 51, qty: 11, num_orders: 3 }, DepthLevel { price: 52, qty: 12, num_orders: 4 }],
            ..Default::default()
        }));
        feed(&mut e, Payload::QuoteTick(QuoteTick { instrument_id: 8, last_trade_price: 55, ..Default::default() }));
        feed(&mut e, Payload::Error(StreamError { code: "x".into(), message: "y".into() }));

        let d = e.take_delta().to_vec();
        assert_eq!(&d[..HEADER_LENGTH], &[3, d[1], 0, 100, 2, 3, 1, 0, 1]);
        assert_eq!(&d[9..12], &[3, 3, 3]); // decode samples
        assert_eq!(&d[12..14], &[100, 9]); // chart tick
        let r = 14;
        assert_eq!(&d[r..r + RECORD_FIXED], &[7, FLAG_LAST_TRADE_TIME, 100, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
        let r = r + RECORD_FIXED;
        // The quote ends depth mode: no depth flag, no book, no OI flag.
        assert_eq!(&d[r..r + RECORD_FIXED], &[8, FLAG_QUOTE, 55, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0]);
        assert_eq!(d.len(), r + RECORD_FIXED);
        assert!(!e.has_pending());
    }

    #[test]
    fn rejects_garbage() {
        let mut e = Engine::new(0);
        assert!(!e.decode(&[0xff, 0xff, 0xff]));
    }
}

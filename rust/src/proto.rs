//! Server-side messages of `proto/sahi_marketdata.proto`, declared by hand
//! with prost's derive macros so the build needs no `protoc`. Field tags and
//! types must match the .proto; the Rust engine only decodes server frames,
//! so client messages are left out. Enum fields are read as raw `int32`
//! (same varint wire format); the engine never looks at them.

#[derive(Clone, PartialEq, prost::Message)]
pub struct ServerMessage {
    #[prost(oneof = "server_message::Payload", tags = "1, 2, 3, 4, 5")]
    pub payload: Option<server_message::Payload>,
}

pub mod server_message {
    #[derive(Clone, PartialEq, prost::Oneof)]
    pub enum Payload {
        #[prost(message, tag = "1")]
        Ack(super::Ack),
        #[prost(message, tag = "2")]
        LtpTick(super::LtpTick),
        #[prost(message, tag = "3")]
        QuoteTick(super::QuoteTick),
        #[prost(message, tag = "4")]
        DepthTick(super::DepthTick),
        #[prost(message, tag = "5")]
        Error(super::StreamError),
    }
}

#[derive(Clone, PartialEq, prost::Message)]
pub struct Ack {
    #[prost(int32, tag = "1")]
    pub action: i32,
    #[prost(int64, repeated, tag = "2")]
    pub instrument_ids: Vec<i64>,
}

#[derive(Clone, PartialEq, prost::Message)]
pub struct StreamError {
    #[prost(string, tag = "1")]
    pub code: String,
    #[prost(string, tag = "2")]
    pub message: String,
}

#[derive(Clone, PartialEq, prost::Message)]
pub struct LtpTick {
    #[prost(int64, tag = "1")]
    pub instrument_id: i64,
    #[prost(int32, tag = "2")]
    pub exchange_segment: i32,
    #[prost(int32, tag = "3")]
    pub instrument_type: i32,
    #[prost(int64, tag = "4")]
    pub last_trade_price: i64,
    #[prost(int64, optional, tag = "5")]
    pub last_trade_time: Option<i64>,
}

#[derive(Clone, PartialEq, prost::Message)]
pub struct QuoteTick {
    #[prost(int64, tag = "1")]
    pub instrument_id: i64,
    #[prost(int32, tag = "2")]
    pub exchange_segment: i32,
    #[prost(int32, tag = "3")]
    pub instrument_type: i32,
    #[prost(int64, tag = "4")]
    pub last_trade_price: i64,
    #[prost(int64, optional, tag = "5")]
    pub last_trade_time: Option<i64>,
    #[prost(int64, tag = "6")]
    pub volume_today: i64,
    #[prost(int64, tag = "7")]
    pub dpr_upper: i64,
    #[prost(int64, tag = "8")]
    pub dpr_lower: i64,
    #[prost(int64, optional, tag = "9")]
    pub prev_open_interest: Option<i64>,
    #[prost(int64, optional, tag = "10")]
    pub open_interest: Option<i64>,
}

#[derive(Clone, PartialEq, prost::Message)]
pub struct DepthLevel {
    #[prost(int64, tag = "1")]
    pub price: i64,
    #[prost(int64, tag = "2")]
    pub qty: i64,
    #[prost(int64, tag = "3")]
    pub num_orders: i64,
}

#[derive(Clone, PartialEq, prost::Message)]
pub struct DepthTick {
    #[prost(int64, tag = "1")]
    pub instrument_id: i64,
    #[prost(int32, tag = "2")]
    pub exchange_segment: i32,
    #[prost(int32, tag = "3")]
    pub instrument_type: i32,
    #[prost(int64, tag = "4")]
    pub last_trade_price: i64,
    #[prost(int64, optional, tag = "5")]
    pub last_trade_time: Option<i64>,
    #[prost(int64, tag = "6")]
    pub volume_today: i64,
    #[prost(int64, tag = "7")]
    pub dpr_upper: i64,
    #[prost(int64, tag = "8")]
    pub dpr_lower: i64,
    #[prost(int64, optional, tag = "9")]
    pub prev_open_interest: Option<i64>,
    #[prost(int64, optional, tag = "10")]
    pub open_interest: Option<i64>,
    #[prost(message, repeated, tag = "11")]
    pub best_buys: Vec<DepthLevel>,
    #[prost(message, repeated, tag = "12")]
    pub best_sells: Vec<DepthLevel>,
    #[prost(int64, tag = "13")]
    pub total_buy_qty: i64,
    #[prost(int64, tag = "14")]
    pub total_sell_qty: i64,
}

#import "AgarMacroServerClient.h"
#import "AgarParityConfig.h"
#import <Network/Network.h>
#import <QuartzCore/QuartzCore.h>
#include <vector>
#include <string>
#include <cstring>
#include <algorithm>

namespace {

enum MacroMsgType : uint8_t {
    MsgHello        = 1,
    MsgInput        = 2,
    MsgSplit        = 3,
    MsgEject        = 4,
    MsgRespawn      = 5,
    MsgPing         = 6,
    MsgLeave        = 7,
    MsgFeedBots     = 8,

    MsgWelcome      = 32,
    MsgRejected     = 33,
    MsgOwnerMeta    = 34,
    MsgFullState    = 35,
    MsgSnapshot     = 36,
    MsgYouDied      = 37,
    MsgPong         = 38,
    MsgServerInfo   = 39,
    MsgEntityCensus = 40
};

struct ByteWriterCpp {
    std::vector<uint8_t> buf;

    void u8(uint8_t v) { buf.push_back(v); }
    void u16(uint16_t v) {
        buf.push_back((uint8_t)(v & 0xFF));
        buf.push_back((uint8_t)((v >> 8) & 0xFF));
    }
    void u32(uint32_t v) {
        uint8_t b[4] = {
            (uint8_t)(v & 0xFF),
            (uint8_t)((v >> 8) & 0xFF),
            (uint8_t)((v >> 16) & 0xFF),
            (uint8_t)((v >> 24) & 0xFF)
        };
        buf.insert(buf.end(), b, b + 4);
    }
    void i32(int32_t v) { u32((uint32_t)v); }
    void f32(float v) {
        uint32_t bits = 0;
        std::memcpy(&bits, &v, 4);
        u32(bits);
    }
    void f64(double v) {
        uint64_t bits = 0;
        std::memcpy(&bits, &v, 8);
        for (int i = 0; i < 8; i++) {
            buf.push_back((uint8_t)((bits >> (i * 8)) & 0xFF));
        }
    }
    void str(NSString *s) {
        const char *utf8 = s ? s.UTF8String : "";
        size_t len = std::strlen(utf8);
        if (len > 65535) len = 65535;
        u16((uint16_t)len);
        buf.insert(buf.end(), utf8, utf8 + len);
    }
};

struct ByteReaderCpp {
    const uint8_t *data;
    size_t size;
    size_t pos = 0;

    bool has(size_t n) const { return pos + n <= size; }
    uint8_t u8() { return has(1) ? data[pos++] : 0; }
    uint16_t u16() {
        if (!has(2)) return 0;
        uint16_t v = (uint16_t)data[pos] | ((uint16_t)data[pos + 1] << 8);
        pos += 2;
        return v;
    }
    uint32_t u32() {
        if (!has(4)) return 0;
        uint32_t v = (uint32_t)data[pos]
                   | ((uint32_t)data[pos + 1] << 8)
                   | ((uint32_t)data[pos + 2] << 16)
                   | ((uint32_t)data[pos + 3] << 24);
        pos += 4;
        return v;
    }
    uint64_t u64() {
        if (!has(8)) return 0;
        uint64_t v = 0;
        for (int i = 0; i < 8; i++) v |= ((uint64_t)data[pos + i] << (i * 8));
        pos += 8;
        return v;
    }
    float f32() {
        uint32_t bits = u32();
        float v = 0.0f;
        std::memcpy(&v, &bits, 4);
        return v;
    }
    double f64() {
        uint64_t bits = u64();
        double v = 0.0;
        std::memcpy(&v, &bits, 8);
        return v;
    }
    NSString *str() {
        uint16_t len = u16();
        if (!has(len)) {
            pos = size;
            return @"";
        }
        NSString *s = [[NSString alloc] initWithBytes:data + pos length:len encoding:NSUTF8StringEncoding];
        pos += len;
        return s ?: @"";
    }
};

} // namespace

@interface AgarMacroServerClient () {
    dispatch_queue_t _queue;
    nw_connection_t _conn;
    NSMutableData *_rxBuffer;
    dispatch_source_t _pingTimer;
    NSString *_pendingNickname;
    NSString *_pendingSkin;
}
@property (nonatomic, readwrite) AgarMacroConnState state;
@property (nonatomic, readwrite, copy) NSString *statusText;
@property (nonatomic, readwrite) double pingMs;
@property (nonatomic, readwrite) double playerMass;
@property (nonatomic, readwrite) uint32_t ownerID;
@property (nonatomic, readwrite) NSInteger liveCellCount;
@end

@implementation AgarMacroServerClient

+ (AgarMacroServerClient *)shared {
    static AgarMacroServerClient *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AgarMacroServerClient alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.agar.parity.macroclient", DISPATCH_QUEUE_SERIAL);
        _rxBuffer = [NSMutableData data];
        _state = AgarMacroConnStateDisconnected;
        _statusText = @"Disconnected";
    }
    return self;
}

- (void)connectToHost:(NSString *)host port:(uint16_t)port nickname:(NSString *)nickname skin:(NSString *)skin {
    dispatch_async(_queue, ^{
        [self teardownConnectionLocked:NO];

        self->_pendingNickname = [nickname copy] ?: @"Player";
        self->_pendingSkin = [skin copy] ?: @"";
        self->_rxBuffer.length = 0;
        self.ownerID = 0;
        self.playerMass = 0.0;
        self.liveCellCount = 0;
        self.pingMs = 0.0;
        self.state = AgarMacroConnStateConnecting;
        self.statusText = [NSString stringWithFormat:@"Connecting %@:%u...", host, port];

        char portBuf[16];
        snprintf(portBuf, sizeof(portBuf), "%u", port);
        nw_endpoint_t endpoint = nw_endpoint_create_host(host.UTF8String ?: "127.0.0.1", portBuf);
        nw_parameters_t params = nw_parameters_create_secure_tcp(
            NW_PARAMETERS_DISABLE_PROTOCOL,
            NW_PARAMETERS_DEFAULT_CONFIGURATION
        );
        nw_connection_t conn = nw_connection_create(endpoint, params);
        self->_conn = conn;
        nw_connection_set_queue(conn, self->_queue);

        __weak AgarMacroServerClient *weakSelf = self;
        nw_connection_set_state_changed_handler(conn, ^(nw_connection_state_t nwState, nw_error_t error) {
            AgarMacroServerClient *strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_conn != conn) return;

            if (nwState == nw_connection_state_ready) {
                strongSelf.statusText = [NSString stringWithFormat:@"Handshake %@:%u...", host, port];
                [strongSelf sendHelloLocked];
                [strongSelf startReceiveLoopLocked:conn];
            } else if (nwState == nw_connection_state_failed || nwState == nw_connection_state_cancelled) {
                if (strongSelf.state != AgarMacroConnStateDisconnected) {
                    strongSelf.state = AgarMacroConnStateError;
                    strongSelf.statusText = error ? @"Connection failed" : @"Disconnected";
                }
                [strongSelf stopPingTimerLocked];
            }
        });

        nw_connection_start(conn);
    });
}

- (void)disconnect {
    dispatch_async(_queue, ^{
        [self teardownConnectionLocked:YES];
    });
}

- (void)teardownConnectionLocked:(BOOL)sendLeavePacket {
    [self stopPingTimerLocked];
    if (_conn) {
        if (sendLeavePacket && self.state == AgarMacroConnStateConnected) {
            ByteWriterCpp w;
            w.u8(MsgLeave);
            [self sendPayloadLocked:w.buf];
        }
        nw_connection_cancel(_conn);
        _conn = nil;
    }
    _rxBuffer.length = 0;
    self.state = AgarMacroConnStateDisconnected;
    self.statusText = @"Disconnected";
    self.ownerID = 0;
    self.playerMass = 0.0;
    self.liveCellCount = 0;
}

- (void)startPingTimerLocked {
    [self stopPingTimerLocked];
    _pingTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_pingTimer, dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, 200 * NSEC_PER_MSEC);
    __weak AgarMacroServerClient *weakSelf = self;
    dispatch_source_set_event_handler(_pingTimer, ^{
        AgarMacroServerClient *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.state != AgarMacroConnStateConnected) return;
        ByteWriterCpp w;
        w.u8(MsgPing);
        w.f64(CACurrentMediaTime());
        [strongSelf sendPayloadLocked:w.buf];
    });
    dispatch_resume(_pingTimer);
}

- (void)stopPingTimerLocked {
    if (_pingTimer) {
        dispatch_source_cancel(_pingTimer);
        _pingTimer = nil;
    }
}

- (void)sendPayloadLocked:(const std::vector<uint8_t> &)payload {
    if (!_conn || payload.empty()) return;
    uint32_t len = (uint32_t)payload.size();
    uint8_t hdr[4] = {
        (uint8_t)(len & 0xFF),
        (uint8_t)((len >> 8) & 0xFF),
        (uint8_t)((len >> 16) & 0xFF),
        (uint8_t)((len >> 24) & 0xFF)
    };
    NSMutableData *frame = [NSMutableData dataWithCapacity:4 + len];
    [frame appendBytes:hdr length:4];
    [frame appendBytes:payload.data() length:len];
    dispatch_data_t dd = dispatch_data_create(frame.bytes, frame.length, _queue, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    nw_connection_send(_conn, dd, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t _Nullable error) {
        (void)error;
    });
}

- (void)sendHelloLocked {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    ByteWriterCpp w;
    w.u8(MsgHello);
    w.u16(4); // ProtoConst.version == 4
    w.str(_pendingNickname ?: @"Player");
    w.str(_pendingSkin ?: @"");
    w.i32((int32_t)cfg.playerLevel);
    w.str(cfg.partyCode ?: @"");
    [self sendPayloadLocked:w.buf];
}

- (void)startReceiveLoopLocked:(nw_connection_t)conn {
    __weak AgarMacroServerClient *weakSelf = self;
    nw_connection_receive(conn, 1, 65536, ^(dispatch_data_t content, nw_content_context_t context, bool is_complete, nw_error_t error) {
        (void)context;
        AgarMacroServerClient *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_conn != conn) return;

        if (content) {
            dispatch_data_apply(content, ^bool(dispatch_data_t region, size_t offset, const void *buffer, size_t size) {
                (void)region; (void)offset;
                [strongSelf->_rxBuffer appendBytes:buffer length:size];
                return true;
            });
            [strongSelf drainFramesLocked];
        }

        if (error || is_complete) {
            if (strongSelf.state != AgarMacroConnStateDisconnected) {
                strongSelf.state = AgarMacroConnStateError;
                strongSelf.statusText = @"Server closed";
            }
            [strongSelf stopPingTimerLocked];
            return;
        }
        [strongSelf startReceiveLoopLocked:conn];
    });
}

- (void)drainFramesLocked {
    while (_rxBuffer.length >= 4) {
        const uint8_t *bytes = (const uint8_t *)_rxBuffer.bytes;
        uint32_t frameLen = (uint32_t)bytes[0]
                          | ((uint32_t)bytes[1] << 8)
                          | ((uint32_t)bytes[2] << 16)
                          | ((uint32_t)bytes[3] << 24);
        if (frameLen == 0 || frameLen > 16 * 1024 * 1024) {
            [self teardownConnectionLocked:NO];
            self.state = AgarMacroConnStateError;
            self.statusText = @"Protocol framing error";
            return;
        }
        if (_rxBuffer.length < 4 + frameLen) break;

        [self handlePacketLocked:bytes + 4 length:frameLen];
        [_rxBuffer replaceBytesInRange:NSMakeRange(0, 4 + frameLen) withBytes:NULL length:0];
    }
}

- (void)handlePacketLocked:(const uint8_t *)data length:(size_t)len {
    if (len < 1) return;
    ByteReaderCpp r{data, len, 0};
    uint8_t msgType = r.u8();

    switch (msgType) {
        case MsgWelcome: {
            uint32_t oid = r.u32();
            float worldSize = r.f32();
            uint8_t hz = r.u8();
            (void)r.f64();
            self.ownerID = oid;
            self.state = AgarMacroConnStateConnected;
            self.statusText = [NSString stringWithFormat:@"Connected #%u (%.0f, %uHz)", oid, worldSize, hz];
            [self startPingTimerLocked];
            break;
        }
        case MsgRejected: {
            NSString *reason = r.str();
            self.state = AgarMacroConnStateError;
            self.statusText = [NSString stringWithFormat:@"Rejected: %@", reason];
            [self stopPingTimerLocked];
            break;
        }
        case MsgSnapshot: {
            (void)r.f64(); // serverTime
            (void)r.u64(); // tick
            uint16_t cellCount = r.u16();
            double totalMass = 0.0;
            NSInteger mine = 0;
            for (uint16_t i = 0; i < cellCount; i++) {
                if (!r.has(21)) break;
                (void)r.u32(); // id
                uint32_t cellOwner = r.u32();
                (void)r.f32(); // x
                (void)r.f32(); // y
                float mass = r.f32();
                (void)r.u8();  // flags
                if (cellOwner == self.ownerID && self.ownerID != 0) {
                    totalMass += mass;
                    mine++;
                }
            }
            if (self.ownerID != 0) {
                self.playerMass = totalMass;
                self.liveCellCount = mine;
            }
            break;
        }
        case MsgYouDied: {
            self.playerMass = 0.0;
            self.liveCellCount = 0;
            self.statusText = [NSString stringWithFormat:@"Eaten (#%u)", self.ownerID];
            break;
        }
        case MsgPong: {
            double clientTime = r.f64();
            self.pingMs = std::max(0.0, (CACurrentMediaTime() - clientTime) * 1000.0);
            break;
        }
        default:
            break;
    }
}

- (void)sendInputX:(float)dx y:(float)dy speed:(float)speed stop:(BOOL)stop {
    dispatch_async(_queue, ^{
        if (self.state != AgarMacroConnStateConnected) return;
        ByteWriterCpp w;
        w.u8(MsgInput);
        uint8_t flags = (!stop && speed > 0.01f) ? 1 : 0;
        w.u8(flags);
        w.f32(dx * speed);
        w.f32(dy * speed);
        w.f32(dx);
        w.f32(dy);
        [self sendPayloadLocked:w.buf];
    });
}

- (void)sendSplit {
    dispatch_async(_queue, ^{
        if (self.state != AgarMacroConnStateConnected) return;
        ByteWriterCpp w;
        w.u8(MsgSplit);
        [self sendPayloadLocked:w.buf];
    });
}

- (void)sendEjectTimes:(uint8_t)times {
    dispatch_async(_queue, ^{
        if (self.state != AgarMacroConnStateConnected) return;
        ByteWriterCpp w;
        w.u8(MsgEject);
        uint16_t clamped = (uint16_t)std::max<int>(1, std::min<int>(times, 60));
        w.u16(clamped);
        [self sendPayloadLocked:w.buf];
    });
}

- (void)sendRespawnWithNickname:(NSString *)nickname skin:(NSString *)skin {
    dispatch_async(_queue, ^{
        if (self.state != AgarMacroConnStateConnected) return;
        if (nickname) self->_pendingNickname = [nickname copy];
        if (skin) self->_pendingSkin = [skin copy];
        ByteWriterCpp w;
        w.u8(MsgRespawn);
        [self sendPayloadLocked:w.buf];
    });
}

- (void)sendFeedBotsCount:(uint8_t)count name:(NSString *)name skin:(NSString *)skin {
    dispatch_async(_queue, ^{
        if (self.state != AgarMacroConnStateConnected) return;
        ByteWriterCpp w;
        w.u8(MsgFeedBots);
        w.u8((uint8_t)std::min<int>(25, count));
        w.str(name ?: @"Player");
        w.str(skin ?: @"");
        [self sendPayloadLocked:w.buf];
    });
}

@end

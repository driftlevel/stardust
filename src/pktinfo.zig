//! IP_PKTINFO helpers for a single UDP socket bound to 0.0.0.0 on a multi-homed host.
//!
//! A wildcard-bound DHCP socket cannot tell which interface a broadcast DISCOVER
//! arrived on, and replies sent to 255.255.255.255 leave via whichever interface
//! the routing table picks for the limited broadcast address (usually the
//! default-route interface). On a host with several networks — e.g. a Proxmox
//! node with a Wi-Fi uplink plus vmbr0/vmbr1 bridges — that means clients on the
//! non-default networks never see a reply.
//!
//! With IP_PKTINFO enabled, recvmsg() reports the ingress ifindex and the local
//! address the packet was addressed to, and sendmsg() can pin the outgoing
//! interface and source address per datagram.

const std = @import("std");
const linux = std.os.linux;

const sol_ip: i32 = 0; // IPPROTO_IP
const ip_pktinfo: i32 = linux.IP.PKTINFO;

/// struct in_pktinfo (linux/in.h)
const InPktinfo = extern struct {
    ifindex: i32,
    spec_dst: [4]u8,
    addr: [4]u8,
};

/// struct cmsghdr — kernel layout: size_t len, int level, int type.
const CmsgHdr = extern struct {
    len: usize,
    level: i32,
    type: i32,
};

const cmsg_align = @sizeOf(usize);

fn cmsgAlign(n: usize) usize {
    return (n + cmsg_align - 1) & ~@as(usize, cmsg_align - 1);
}

const cmsg_hdr_len = cmsgAlign(@sizeOf(CmsgHdr));
/// CMSG_LEN(sizeof(struct in_pktinfo))
const pktinfo_cmsg_len = cmsg_hdr_len + @sizeOf(InPktinfo);
/// CMSG_SPACE(sizeof(struct in_pktinfo))
const pktinfo_cmsg_space = cmsg_hdr_len + cmsgAlign(@sizeOf(InPktinfo));

/// Ancillary data returned alongside a received datagram.
pub const RecvInfo = struct {
    len: usize,
    src: std.posix.sockaddr.in,
    /// Present when the kernel supplied an IP_PKTINFO control message.
    pktinfo: ?struct {
        /// Interface the datagram arrived on.
        ifindex: u32,
        /// Local address the kernel would use as source for a reply
        /// (the destination address for unicast datagrams).
        spec_dst: [4]u8,
        /// Destination address from the IP header (may be 255.255.255.255).
        dst: [4]u8,
    },
};

/// Enable IP_PKTINFO delivery on a UDP socket.
pub fn enable(fd: std.posix.fd_t) !void {
    try std.posix.setsockopt(fd, sol_ip, @intCast(ip_pktinfo), &std.mem.toBytes(@as(c_int, 1)));
}

/// Receive one datagram plus its IP_PKTINFO ancillary data (if any).
pub fn recv(fd: std.posix.fd_t, buf: []u8) !RecvInfo {
    var src: std.posix.sockaddr.in = undefined;
    var iov = [1]std.posix.iovec{.{ .base = buf.ptr, .len = buf.len }};
    var control: [128]u8 align(@alignOf(CmsgHdr)) = undefined;
    var msg = linux.msghdr{
        .name = @ptrCast(&src),
        .namelen = @sizeOf(std.posix.sockaddr.in),
        .iov = &iov,
        .iovlen = 1,
        .control = &control,
        .controllen = control.len,
        .flags = 0,
    };

    const n: usize = while (true) {
        const rc = linux.recvmsg(fd, &msg, 0);
        switch (linux.E.init(rc)) {
            .SUCCESS => break rc,
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .NOMEM, .NOBUFS => return error.SystemResources,
            .CONNREFUSED => return error.ConnectionRefused,
            else => |e| return std.posix.unexpectedErrno(e),
        }
    };

    var result = RecvInfo{ .len = n, .src = src, .pktinfo = null };
    if (parsePktinfo(control[0..@min(msg.controllen, control.len)])) |pi| {
        result.pktinfo = .{
            .ifindex = @bitCast(pi.ifindex),
            .spec_dst = pi.spec_dst,
            .dst = pi.addr,
        };
    }
    return result;
}

/// Parse an IP_PKTINFO control message out of a recvmsg control buffer.
fn parsePktinfo(control: []const u8) ?InPktinfo {
    var off: usize = 0;
    while (off + cmsg_hdr_len <= control.len) {
        const hdr = std.mem.bytesToValue(CmsgHdr, control[off..][0..@sizeOf(CmsgHdr)]);
        if (hdr.len < cmsg_hdr_len or off + hdr.len > control.len) return null;
        if (hdr.level == sol_ip and hdr.type == ip_pktinfo and hdr.len >= pktinfo_cmsg_len) {
            return std.mem.bytesToValue(InPktinfo, control[off + cmsg_hdr_len ..][0..@sizeOf(InPktinfo)]);
        }
        off += cmsgAlign(hdr.len);
    }
    return null;
}

/// Send a datagram, pinning the outgoing interface (`ifindex`, 0 = let routing
/// decide) and the source address (`src_ip`, 0.0.0.0 = let routing decide).
pub fn send(
    fd: std.posix.fd_t,
    data: []const u8,
    dst: std.posix.sockaddr.in,
    ifindex: u32,
    src_ip: [4]u8,
) !void {
    var iov = [1]std.posix.iovec_const{.{ .base = data.ptr, .len = data.len }};
    var control: [pktinfo_cmsg_space]u8 align(@alignOf(CmsgHdr)) = [_]u8{0} ** pktinfo_cmsg_space;
    encodePktinfo(&control, ifindex, src_ip);
    const msg = linux.msghdr_const{
        .name = @ptrCast(&dst),
        .namelen = @sizeOf(std.posix.sockaddr.in),
        .iov = &iov,
        .iovlen = 1,
        .control = &control,
        .controllen = control.len,
        .flags = 0,
    };
    while (true) {
        const rc = linux.sendmsg(fd, &msg, 0);
        switch (linux.E.init(rc)) {
            .SUCCESS => return,
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .ACCES => return error.AccessDenied,
            .NETUNREACH => return error.NetworkUnreachable,
            .HOSTUNREACH => return error.HostUnreachable,
            .NOBUFS, .NOMEM => return error.SystemResources,
            .INVAL => return error.InvalidArgument,
            .NODEV, .NXIO => return error.NoDevice,
            .ADDRNOTAVAIL => return error.AddressNotAvailable,
            else => |e| return std.posix.unexpectedErrno(e),
        }
    }
}

fn encodePktinfo(control: *[pktinfo_cmsg_space]u8, ifindex: u32, src_ip: [4]u8) void {
    const hdr = CmsgHdr{ .len = pktinfo_cmsg_len, .level = sol_ip, .type = ip_pktinfo };
    @memcpy(control[0..@sizeOf(CmsgHdr)], std.mem.asBytes(&hdr));
    const info = InPktinfo{ .ifindex = @bitCast(ifindex), .spec_dst = src_ip, .addr = .{ 0, 0, 0, 0 } };
    @memcpy(control[cmsg_hdr_len..][0..@sizeOf(InPktinfo)], std.mem.asBytes(&info));
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "pktinfo: encode/parse round trip" {
    var control: [pktinfo_cmsg_space]u8 align(@alignOf(CmsgHdr)) = [_]u8{0} ** pktinfo_cmsg_space;
    encodePktinfo(&control, 7, .{ 10, 1, 2, 3 });
    const info = parsePktinfo(&control) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(i32, 7), info.ifindex);
    try std.testing.expectEqual([4]u8{ 10, 1, 2, 3 }, info.spec_dst);
}

test "pktinfo: parse rejects truncated control buffer" {
    var control: [pktinfo_cmsg_space]u8 align(@alignOf(CmsgHdr)) = [_]u8{0} ** pktinfo_cmsg_space;
    encodePktinfo(&control, 7, .{ 10, 1, 2, 3 });
    try std.testing.expect(parsePktinfo(control[0 .. pktinfo_cmsg_len - 1]) == null);
    try std.testing.expect(parsePktinfo(control[0..0]) == null);
}

test "pktinfo: loopback recv reports ingress interface and local address" {
    const rx = try std.posix.socket(std.posix.AF.INET, std.posix.SOCK.DGRAM, std.posix.IPPROTO.UDP);
    defer std.posix.close(rx);
    try enable(rx);
    var addr = std.posix.sockaddr.in{ .family = std.posix.AF.INET, .port = 0, .addr = @bitCast([4]u8{ 127, 0, 0, 1 }) };
    try std.posix.bind(rx, @ptrCast(&addr), @sizeOf(std.posix.sockaddr.in));
    var alen: std.posix.socklen_t = @sizeOf(std.posix.sockaddr.in);
    try std.posix.getsockname(rx, @ptrCast(&addr), &alen);

    const tx = try std.posix.socket(std.posix.AF.INET, std.posix.SOCK.DGRAM, std.posix.IPPROTO.UDP);
    defer std.posix.close(tx);
    try send(tx, "hello", addr, 0, .{ 127, 0, 0, 1 });

    var buf: [64]u8 = undefined;
    const info = try recv(rx, &buf);
    try std.testing.expectEqualStrings("hello", buf[0..info.len]);
    const pi = info.pktinfo orelse return error.TestUnexpectedResult;
    try std.testing.expect(pi.ifindex != 0);
    try std.testing.expectEqual([4]u8{ 127, 0, 0, 1 }, pi.spec_dst);
    try std.testing.expectEqual([4]u8{ 127, 0, 0, 1 }, pi.dst);
}

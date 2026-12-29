mod installer;
static SESSION: std::sync::Mutex<Option<([u8; 32], Tunn)>> = std::sync::Mutex::new(None);
use boringtun::{
    noise::{Tunn, TunnResult},
    x25519::{PublicKey, StaticSecret},
};
use socket2::{Domain, Socket, Type};
use std::{
    io::{self, Read, Write},
    net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream, UdpSocket},
    thread,
    time::{Duration, Instant},
};

const CLIENT: Ipv4Addr = Ipv4Addr::new(10, 77, 32, 2);
const PEER: Ipv4Addr = Ipv4Addr::new(10, 77, 32, 1);
const WAIT: Duration = Duration::from_secs(6);

fn reflect(p: &mut [u8], port: u16) -> bool {
    if p.len() < 40
        || p[0] != 0x45
        || p[9] != 6
        || p[6] & 0x3f != 0
        || p[7] != 0
        || u16::from_be_bytes([p[2], p[3]]) as usize != p.len()
        || p[12..16] != CLIENT.octets()
        || p[16..20] != PEER.octets()
        || (port != 0 && p[20..22] != port.to_be_bytes() && p[22..24] != port.to_be_bytes())
    {
        return false;
    }
    // Address permutation leaves both IPv4 and TCP checksum sums unchanged.
    p[12..20].rotate_left(4);
    true
}

fn process(tunnel: &mut Tunn, data: &[u8], port: u16, mut send: impl FnMut(&[u8])) -> bool {
    let mut inner = [0u8; 4096];
    let mut outer = [0u8; 4200];
    match tunnel.decapsulate(Some(Ipv4Addr::LOCALHOST.into()), data, &mut inner) {
        TunnResult::WriteToNetwork(out) => send(out),
        TunnResult::WriteToTunnelV4(p, _) => {
            if reflect(p, port) {
                if let TunnResult::WriteToNetwork(out) = tunnel.encapsulate(p, &mut outer) {
                    send(out);
                    return true;
                }
            }
        }
        _ => {}
    }
    false
}

fn exchange(
    client: Ipv4Addr,
    peer: Ipv4Addr,
    listener: TcpListener,
    relay: Option<(UdpSocket, &mut Tunn)>,
) -> io::Result<bool> {
    let port = listener.local_addr()?.port();
    listener.set_nonblocking(true)?;
    let mut token = [0; 32];
    getrandom::getrandom(&mut token).map_err(|_| io::Error::other("random"))?;
    let mut seen = relay.is_none();
    let mut relay = relay;
    let started = Instant::now();
    thread::scope(|scope| {
        let caller = scope.spawn(move || -> io::Result<()> {
            let s = Socket::new(Domain::IPV4, Type::STREAM, None)?;
            s.bind(&SocketAddrV4::new(client, 0).into())?;
            s.connect_timeout(&SocketAddrV4::new(peer, port).into(), WAIT)?;
            let mut c = TcpStream::from(s);
            c.set_write_timeout(Some(Duration::from_secs(1)))?;
            c.write_all(&token)
        });
        let mut rx = None;
        let mut received = [0; 32];
        let mut n = 0;
        let mut buf = [0; 4096];
        while started.elapsed() < WAIT {
            if let Some((udp, tun)) = &mut relay {
                match udp.recv_from(&mut buf) {
                    Ok((count, addr)) if addr.ip().is_loopback() && count > 0 => {
                        seen |= process(tun, &buf[..count], port, |out| {
                            let _ = udp.send_to(out, addr);
                        });
                    }
                    Err(e) if e.kind() != io::ErrorKind::WouldBlock => return Err(e),
                    _ => {}
                }
            }
            if rx.is_none() {
                if let Ok((stream, addr)) = listener.accept() {
                    if addr.ip() == peer {
                        stream.set_nonblocking(true)?;
                        rx = Some(stream)
                    }
                }
            }
            if let Some(s) = &mut rx {
                match s.read(&mut received[n..]) {
                    Ok(0) => break,
                    Ok(len) => {
                        n += len;
                        if n == token.len() {
                            break;
                        }
                    }
                    Err(e) if e.kind() == io::ErrorKind::WouldBlock => {}
                    Err(e) => return Err(e),
                }
            }
            thread::sleep(Duration::from_millis(3));
        }
        Ok(caller.join().is_ok_and(|result| result.is_ok())
            && seen
            && n == token.len()
            && received == token)
    })
}

// 1 Orbit WireGuard, 2 LocalDevVPN route, 0 neither, negative diagnostics.
// SAFETY: Swift holds two 32-byte buffers for the duration of this synchronous call.
#[no_mangle]
pub unsafe extern "C" fn orbit_probe(secret: *const [u8; 32], public: *const [u8; 32]) -> i32 {
    if secret.is_null() || public.is_null() {
        return -3;
    }
    if let Ok(listener) = TcpListener::bind((CLIENT, 0)) {
        let Ok(udp) = UdpSocket::bind((Ipv4Addr::LOCALHOST, 51832)) else {
            return -2;
        };
        if udp.set_nonblocking(true).is_err() {
            return -2;
        }
        // Keep the current authenticated session across checks while Orbit is running.
        // The UDP listener itself exists only during a test.
        let Ok(mut slot) = SESSION.try_lock() else {
            return -2;
        };
        if slot.as_ref().is_some_and(|(id, _)| id != &*public) {
            *slot = None;
        }
        let (_, tunnel) = slot.get_or_insert_with(|| {
            (
                *public,
                Tunn::new(
                    StaticSecret::from(*secret),
                    PublicKey::from(*public),
                    None,
                    None,
                    1,
                    None,
                ),
            )
        });
        return if exchange(CLIENT, PEER, listener, Some((udp, tunnel))).unwrap_or(false) {
            1
        } else {
            -1
        };
    }
    let local = Ipv4Addr::new(10, 7, 1, 1);
    if let Ok(listener) = TcpListener::bind((local, 0)) {
        return if exchange(local, Ipv4Addr::new(10, 7, 0, 1), listener, None).unwrap_or(false) {
            2
        } else {
            -1
        };
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn encrypted_roundtrip() {
        let key = || {
            let mut v = [0; 32];
            getrandom::getrandom(&mut v).unwrap();
            StaticSecret::from(v)
        };
        let a = key();
        let b = key();
        let ap = PublicKey::from(&a);
        let mut client = Tunn::new(a, PublicKey::from(&b), None, None, 3, None);
        let mut server = Tunn::new(b, ap, None, None, 1, None);
        let mut pkt = [0; 40];
        pkt[0] = 0x45;
        pkt[3] = 40;
        pkt[9] = 6;
        pkt[12..16].copy_from_slice(&CLIENT.octets());
        pkt[16..20].copy_from_slice(&PEER.octets());
        pkt[23] = 88;
        assert!(!reflect(&mut pkt, 77));
        let mut buf = [0; 1024];
        let mut reply = vec![];
        let TunnResult::WriteToNetwork(init) = client.encapsulate(&pkt, &mut buf) else {
            panic!()
        };
        process(&mut server, init, 88, |x| reply = x.to_vec());
        let TunnResult::WriteToNetwork(ack) = client.decapsulate(None, &reply, &mut buf) else {
            panic!()
        };
        process(&mut server, ack, 88, |_| {});
        let TunnResult::WriteToNetwork(data) = client.decapsulate(None, &[], &mut buf) else {
            panic!()
        };
        assert!(process(&mut server, data, 88, |x| reply = x.to_vec()));
        let TunnResult::WriteToTunnelV4(got, _) = client.decapsulate(None, &reply, &mut buf) else {
            panic!()
        };
        assert_eq!(got[12..16], PEER.octets());
        assert_eq!(got[16..20], CLIENT.octets());
        assert!(!process(&mut server, &[1, 2, 3], 88, |_| panic!()));
    }
    #[test]
    fn tcp_challenge() {
        let ip = Ipv4Addr::LOCALHOST;
        assert!(exchange(ip, ip, TcpListener::bind((ip, 0)).unwrap(), None).unwrap());
    }
}

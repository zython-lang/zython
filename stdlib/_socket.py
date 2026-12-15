"""_socket: the system's sockets, the part of `socket` written over them.

`socket.socket` (CPython's socket.py) derives from `_socket.socket`. Each
operation here is one call of the system on the socket's descriptor
(`_zysocket`); a timeout waits for the descriptor before the call, as
CPython's socketmodule.c does.
"""

import sys as _sys
import _zysocket

AF_UNSPEC = _zysocket.AF_UNSPEC
AF_INET = _zysocket.AF_INET
AF_INET6 = _zysocket.AF_INET6
AF_UNIX = _zysocket.AF_UNIX

SOCK_STREAM = _zysocket.SOCK_STREAM
SOCK_DGRAM = _zysocket.SOCK_DGRAM
SOCK_RAW = _zysocket.SOCK_RAW
SOCK_RDM = _zysocket.SOCK_RDM
SOCK_SEQPACKET = _zysocket.SOCK_SEQPACKET
if _sys.platform == "linux":
    SOCK_NONBLOCK = _zysocket.SOCK_NONBLOCK
    SOCK_CLOEXEC = _zysocket.SOCK_CLOEXEC

SOL_SOCKET = _zysocket.SOL_SOCKET
SO_DEBUG = _zysocket.SO_DEBUG
SO_REUSEADDR = _zysocket.SO_REUSEADDR
SO_TYPE = _zysocket.SO_TYPE
SO_ERROR = _zysocket.SO_ERROR
SO_DONTROUTE = _zysocket.SO_DONTROUTE
SO_BROADCAST = _zysocket.SO_BROADCAST
SO_SNDBUF = _zysocket.SO_SNDBUF
SO_RCVBUF = _zysocket.SO_RCVBUF
SO_KEEPALIVE = _zysocket.SO_KEEPALIVE
SO_OOBINLINE = _zysocket.SO_OOBINLINE
SO_LINGER = _zysocket.SO_LINGER
SO_REUSEPORT = _zysocket.SO_REUSEPORT
SO_RCVLOWAT = _zysocket.SO_RCVLOWAT
SO_SNDLOWAT = _zysocket.SO_SNDLOWAT
SO_RCVTIMEO = _zysocket.SO_RCVTIMEO
SO_SNDTIMEO = _zysocket.SO_SNDTIMEO
SO_ACCEPTCONN = _zysocket.SO_ACCEPTCONN
SOMAXCONN = _zysocket.SOMAXCONN

IPPROTO_IP = _zysocket.IPPROTO_IP
IPPROTO_ICMP = _zysocket.IPPROTO_ICMP
IPPROTO_TCP = _zysocket.IPPROTO_TCP
IPPROTO_UDP = _zysocket.IPPROTO_UDP
IPPROTO_IPV6 = _zysocket.IPPROTO_IPV6
IPPROTO_ICMPV6 = _zysocket.IPPROTO_ICMPV6
IPPROTO_RAW = _zysocket.IPPROTO_RAW

TCP_NODELAY = _zysocket.TCP_NODELAY
TCP_MAXSEG = _zysocket.TCP_MAXSEG
TCP_KEEPIDLE = _zysocket.TCP_KEEPIDLE
TCP_KEEPINTVL = _zysocket.TCP_KEEPINTVL
TCP_KEEPCNT = _zysocket.TCP_KEEPCNT

IPV6_V6ONLY = _zysocket.IPV6_V6ONLY
IPV6_UNICAST_HOPS = _zysocket.IPV6_UNICAST_HOPS
IPV6_MULTICAST_IF = _zysocket.IPV6_MULTICAST_IF
IPV6_MULTICAST_HOPS = _zysocket.IPV6_MULTICAST_HOPS
IPV6_MULTICAST_LOOP = _zysocket.IPV6_MULTICAST_LOOP
IPV6_JOIN_GROUP = _zysocket.IPV6_JOIN_GROUP
IPV6_LEAVE_GROUP = _zysocket.IPV6_LEAVE_GROUP

IP_TOS = _zysocket.IP_TOS
IP_TTL = _zysocket.IP_TTL
IP_MULTICAST_IF = _zysocket.IP_MULTICAST_IF
IP_MULTICAST_TTL = _zysocket.IP_MULTICAST_TTL
IP_MULTICAST_LOOP = _zysocket.IP_MULTICAST_LOOP
IP_ADD_MEMBERSHIP = _zysocket.IP_ADD_MEMBERSHIP
IP_DROP_MEMBERSHIP = _zysocket.IP_DROP_MEMBERSHIP

MSG_OOB = _zysocket.MSG_OOB
MSG_PEEK = _zysocket.MSG_PEEK
MSG_DONTROUTE = _zysocket.MSG_DONTROUTE
MSG_TRUNC = _zysocket.MSG_TRUNC
MSG_DONTWAIT = _zysocket.MSG_DONTWAIT
MSG_EOR = _zysocket.MSG_EOR
MSG_WAITALL = _zysocket.MSG_WAITALL
if _sys.platform == "linux":
    MSG_NOSIGNAL = _zysocket.MSG_NOSIGNAL

SHUT_RD = _zysocket.SHUT_RD
SHUT_WR = _zysocket.SHUT_WR
SHUT_RDWR = _zysocket.SHUT_RDWR

AI_PASSIVE = _zysocket.AI_PASSIVE
AI_CANONNAME = _zysocket.AI_CANONNAME
AI_NUMERICHOST = _zysocket.AI_NUMERICHOST
AI_V4MAPPED = _zysocket.AI_V4MAPPED
AI_ALL = _zysocket.AI_ALL
AI_ADDRCONFIG = _zysocket.AI_ADDRCONFIG
AI_NUMERICSERV = _zysocket.AI_NUMERICSERV

NI_NUMERICHOST = _zysocket.NI_NUMERICHOST
NI_NUMERICSERV = _zysocket.NI_NUMERICSERV
NI_NOFQDN = _zysocket.NI_NOFQDN
NI_NAMEREQD = _zysocket.NI_NAMEREQD
NI_DGRAM = _zysocket.NI_DGRAM
NI_MAXHOST = 1025
NI_MAXSERV = 32

EAI_AGAIN = -3
EAI_BADFLAGS = -1
EAI_FAIL = -4
EAI_FAMILY = -6
EAI_MEMORY = -10
EAI_NODATA = -5
EAI_NONAME = -2
EAI_SERVICE = -8
EAI_SOCKTYPE = -7
EAI_SYSTEM = -11

INADDR_ANY = 0
INADDR_BROADCAST = 0xffffffff
INADDR_LOOPBACK = 0x7f000001
INADDR_NONE = 0xffffffff

has_ipv6 = True

error = OSError
timeout = TimeoutError


class herror(OSError):
    """An error of the host database (`gethostbyaddr`)."""


class gaierror(OSError):
    """An error of the address resolver (`getaddrinfo`)."""


_default_timeout = None


def getdefaulttimeout():
    """getdefaulttimeout() -> timeout

    The default timeout in seconds of new socket objects, None for none."""
    return _default_timeout


def _timeout_value(value):
    if value is None:
        return None
    if not isinstance(value, (int, float)):
        raise TypeError("'%s' object cannot be interpreted as an integer or float" % type(value).__name__)
    if value < 0:
        raise ValueError("Timeout value out of range")
    return float(value)


def setdefaulttimeout(timeout):
    """setdefaulttimeout(timeout)

    The default timeout in seconds of new socket objects (None for none)."""
    global _default_timeout
    _default_timeout = _timeout_value(timeout)


class socket:
    """socket(family=AF_INET, type=SOCK_STREAM, proto=0) -> socket object
    socket(family=-1, type=-1, proto=-1, fileno=None) -> socket object

    Open a socket of the given type. The family defaults to AF_INET, the type
    to SOCK_STREAM and the protocol to 0; with `fileno`, the socket is the
    open descriptor it names."""

    def __init__(self, family=-1, type=-1, proto=-1, fileno=None):
        if fileno is None:
            if family == -1:
                family = AF_INET
            if type == -1:
                type = SOCK_STREAM
            if proto == -1:
                proto = 0
            fd = _zysocket.socket(family, type, proto)
        else:
            if isinstance(fileno, float):
                raise TypeError("'float' object cannot be interpreted as an integer")
            fd = fileno
            if fd < 0:
                raise ValueError("negative file descriptor")
            if family == -1:
                family = AF_INET
            if type == -1:
                type = _zysocket.getsockopt(fd, SOL_SOCKET, SO_TYPE, 0)
            if proto == -1:
                proto = 0
        self._fd = fd
        self._family = family
        self._type = type
        self._proto = proto
        self._timeout = _default_timeout
        if _sys.platform == "linux" and type & SOCK_NONBLOCK:
            self._timeout = 0.0
        if self._timeout is not None:
            _zysocket.setblocking(fd, 0)

    @property
    def family(self):
        """the socket family"""
        return self._family

    @property
    def type(self):
        """the socket type"""
        if _sys.platform == "linux":
            return self._type & ~(SOCK_NONBLOCK | SOCK_CLOEXEC)
        return self._type

    @property
    def proto(self):
        """the socket protocol"""
        return self._proto

    @property
    def timeout(self):
        """the socket timeout"""
        return self._timeout

    def __repr__(self):
        return "<socket object, fd=%d, family=%d, type=%d, proto=%d>" % (self._fd, self._family, self._type, self._proto)

    def _wait(self, write):
        """With a timeout, wait for the descriptor to be ready for that long."""
        t = self._timeout
        if t is not None and t > 0:
            if not _zysocket.wait(self._fd, 1 if write else 0, t):
                raise TimeoutError("timed out")

    def fileno(self):
        """fileno() -> integer

        The socket's descriptor (-1 once it is closed)."""
        return self._fd

    def detach(self):
        """detach()

        Close the socket object without closing its descriptor, and return
        the descriptor."""
        fd = self._fd
        self._fd = -1
        return fd

    def close(self):
        """close()

        Close the socket. It cannot be used after this call."""
        fd = self._fd
        if fd >= 0:
            self._fd = -1
            _zysocket.close(fd)

    def connect(self, address):
        """connect(address)

        Connect the socket to a remote address. For IP sockets, the address
        is a pair (host, port)."""
        t = self._timeout
        _zysocket.connect(self._fd, self._family, address, -1.0 if t is None else t)

    def connect_ex(self, address):
        """connect_ex(address) -> errno

        Like connect(address), but the error number instead of the exception
        (0 when it connected)."""
        try:
            self.connect(address)
        except gaierror:
            raise
        except OSError as e:
            if e.errno is None:
                raise
            return e.errno
        return 0

    def bind(self, address):
        """bind(address)

        Bind the socket to a local address. For IP sockets, the address is a
        pair (host, port); the host must refer to the local host."""
        _zysocket.bind(self._fd, self._family, address)

    def listen(self, backlog=None):
        """listen([backlog])

        Accept connections, with up to `backlog` of them waiting (a
        reasonable value when it is not given)."""
        if backlog is None:
            backlog = min(SOMAXCONN, 128)
        if backlog < 0:
            backlog = 0
        _zysocket.listen(self._fd, backlog)

    def _accept(self):
        """_accept() -> (integer, address info)

        Wait for an incoming connection: its descriptor and the address of
        the client."""
        self._wait(False)
        return _zysocket.accept(self._fd)

    def send(self, data, flags=0):
        """send(data[, flags]) -> count

        Send a data string to the socket. Return the number of bytes sent;
        this may be less than len(data)."""
        self._wait(True)
        return _zysocket.send(self._fd, _bytes(data), flags)

    def sendall(self, data, flags=0):
        """sendall(data[, flags])

        Send a data string to the socket, every byte of it (None), or raise
        the error that stopped it."""
        data = _bytes(data)
        sent = 0
        n = len(data)
        while sent < n:
            self._wait(True)
            sent += _zysocket.send(self._fd, data[sent:] if sent else data, flags)

    def sendto(self, data, flags_or_addr, addr=None):
        """sendto(data[, flags], address) -> count

        Like send(data, flags) but to the given address (an unconnected
        socket)."""
        if addr is None:
            flags = 0
            addr = flags_or_addr
        else:
            flags = flags_or_addr
        self._wait(True)
        return _zysocket.sendto(self._fd, _bytes(data), flags, self._family, addr)

    def recv(self, bufsize, flags=0):
        """recv(buffersize[, flags]) -> data

        Receive up to buffersize bytes from the socket; b'' when the other
        end closed it."""
        self._wait(False)
        return _zysocket.recv(self._fd, bufsize, flags)

    def recv_into(self, buffer, nbytes=0, flags=0):
        """recv_into(buffer, [nbytes[, flags]]) -> nbytes_read

        Like recv(nbytes, flags), into the buffer."""
        if nbytes < 0:
            raise ValueError("negative buffersize in recv_into")
        size = len(buffer)
        if nbytes == 0:
            nbytes = size
        elif nbytes > size:
            raise ValueError("buffer too small for requested bytes")
        data = self.recv(nbytes, flags)
        n = len(data)
        buffer[:n] = data
        return n

    def recvfrom(self, bufsize, flags=0):
        """recvfrom(buffersize[, flags]) -> (data, address info)

        Like recv(buffersize, flags) but also the sender's address."""
        self._wait(False)
        return _zysocket.recvfrom(self._fd, bufsize, flags)

    def recvfrom_into(self, buffer, nbytes=0, flags=0):
        """recvfrom_into(buffer[, nbytes[, flags]]) -> (nbytes, address info)

        Like recv_into(buffer[, nbytes[, flags]]) but also the sender's
        address."""
        if nbytes < 0:
            raise ValueError("negative buffersize in recvfrom_into")
        size = len(buffer)
        if nbytes == 0:
            nbytes = size
        elif nbytes > size:
            raise ValueError("nbytes is greater than the length of the buffer")
        data, addr = self.recvfrom(nbytes, flags)
        n = len(data)
        buffer[:n] = data
        return n, addr

    def shutdown(self, how):
        """shutdown(flag)

        Shut down the reading side of the socket (SHUT_RD), the writing side
        (SHUT_WR), or both (SHUT_RDWR)."""
        _zysocket.shutdown(self._fd, how)

    def getsockname(self):
        """getsockname() -> address info

        The address of the local endpoint."""
        return _zysocket.name(self._fd, 0)

    def getpeername(self):
        """getpeername() -> address info

        The address of the remote endpoint."""
        return _zysocket.name(self._fd, 1)

    def setsockopt(self, level, optname, value, optlen=None):
        """setsockopt(level, option, value: int)
        setsockopt(level, option, value: buffer)
        setsockopt(level, option, None, optlen: int)

        Set a socket option."""
        if value is None:
            value = bytes(optlen)
        _zysocket.setsockopt(self._fd, level, optname, value)

    def getsockopt(self, level, optname, buflen=0):
        """getsockopt(level, option[, buffersize]) -> value

        Get a socket option: an int, or the bytes of `buffersize` of them."""
        return _zysocket.getsockopt(self._fd, level, optname, buflen)

    def setblocking(self, flag):
        """setblocking(flag)

        Set the socket to blocking (flag true) or non-blocking (false)."""
        self.settimeout(None if flag else 0.0)

    def getblocking(self):
        """getblocking()

        True if the socket is blocking (its timeout is not 0.0)."""
        return self._timeout != 0.0

    def settimeout(self, timeout):
        """settimeout(timeout)

        A timeout in seconds for the blocking operations (a float), 0.0 for a
        non-blocking socket, None for none."""
        t = _timeout_value(timeout)
        self._timeout = t
        _zysocket.setblocking(self._fd, 1 if t is None else 0)

    def gettimeout(self):
        """gettimeout() -> timeout

        The timeout in seconds of the socket's operations, None for none."""
        return self._timeout


def _bytes(data):
    """The bytes to send: a bytes-like object's."""
    if isinstance(data, (bytes, bytearray)):
        return data
    if isinstance(data, str):
        raise TypeError("a bytes-like object is required, not 'str'")
    return bytes(data)


def _idna(host):
    """A host name as the resolver takes it (the "idna" codec's bytes): an
    ASCII name is itself (RFC 3490 ToASCII leaves an ASCII label as it is,
    1 to 63 characters long)."""
    if not host.isascii():
        return host.encode("idna")
    labels = host.split(".")
    if labels and labels[-1] == "":
        labels = labels[:-1]
    for label in labels:
        if not 0 < len(label) < 64:
            raise UnicodeError("label empty or too long")
    return host.encode("ascii")


def getaddrinfo(host, port, family=0, type=0, proto=0, flags=0):
    """getaddrinfo(host, port [, family, type, proto, flags])
        -> list of (family, type, proto, canonname, sockaddr)

    Resolve host and port into addrinfo struct."""
    if isinstance(host, str):
        host = _idna(host)
    r = _zysocket.getaddrinfo(host, port, family, type, proto, flags)
    if isinstance(r, int):
        raise gaierror(r, _zysocket.gai_strerror(r))
    return r


def gethostname():
    """gethostname() -> string

    The current host name."""
    return _zysocket.gethostname()


def gethostbyname(hostname):
    """gethostbyname(host) -> address

    The IPv4 address of a host, as a string ('100.50.200.5')."""
    return getaddrinfo(hostname, None, AF_INET)[0][4][0]


def gethostbyname_ex(hostname):
    """gethostbyname_ex(host) -> (name, aliaslist, addresslist)

    The host's name, its aliases and its IPv4 addresses."""
    infos = getaddrinfo(hostname, None, AF_INET, SOCK_STREAM, 0, AI_CANONNAME)
    name = infos[0][3] or hostname
    addrs = []
    for info in infos:
        a = info[4][0]
        if a not in addrs:
            addrs.append(a)
    return (name, [], addrs)


def gethostbyaddr(ip):
    """gethostbyaddr(host) -> (name, aliaslist, addresslist)

    The host's name, its aliases and addresses, from its address."""
    r = _zysocket.gethostbyaddr(ip)
    if r is None:
        raise herror(1, "Unknown host")
    return r


def _services(path):
    """The (name, port, protocol) lines of the system's services table."""
    out = []
    try:
        f = open(path)
    except OSError:
        return out
    with f:
        for line in f:
            line = line.split("#", 1)[0].split()
            if len(line) < 2 or "/" not in line[1]:
                continue
            port, _, proto = line[1].partition("/")
            if not port.isdigit():
                continue
            for name in [line[0]] + line[2:]:
                out.append((name, int(port), proto))
    return out


def _services_path():
    if _sys.platform == "win32":
        import os
        return os.path.join(os.environ.get("SystemRoot", "C:\\Windows"), "System32", "drivers", "etc", "services")
    return "/etc/services"


def getservbyname(servicename, protocolname=None):
    """getservbyname(servicename[, protocolname]) -> integer

    The port number of a service and protocol."""
    for name, port, proto in _services(_services_path()):
        if name == servicename and (protocolname is None or proto == protocolname):
            return port
    raise OSError("service/proto not found")


def getservbyport(port, protocolname=None):
    """getservbyport(port[, protocolname]) -> string

    The service name of a port number and protocol."""
    if not 0 <= port <= 65535:
        raise OverflowError("getservbyport: port must be 0-65535.")
    for name, p, proto in _services(_services_path()):
        if p == port and (protocolname is None or proto == protocolname):
            return name
    raise OSError("port/proto not found")


_PROTOCOLS = {"ip": 0, "icmp": 1, "igmp": 2, "tcp": 6, "udp": 17, "ipv6": 41, "icmpv6": 58, "raw": 255}


def getprotobyname(name):
    """getprotobyname(name) -> integer

    The protocol number of a protocol name."""
    try:
        return _PROTOCOLS[name]
    except KeyError:
        raise OSError("protocol not found") from None


def getnameinfo(sockaddr, flags):
    """getnameinfo(sockaddr, flags) --> (host, port)

    The host and port of a socket address."""
    if not isinstance(sockaddr, tuple) or len(sockaddr) < 2:
        raise TypeError("getnameinfo() argument 1 must be a tuple")
    host, port = sockaddr[0], sockaddr[1]
    if not flags & NI_NUMERICHOST:
        try:
            host = gethostbyaddr(host)[0]
        except OSError:
            if flags & NI_NAMEREQD:
                raise gaierror(EAI_NONAME, "Name or service not known") from None
    if flags & NI_NUMERICSERV:
        serv = str(port)
    else:
        try:
            serv = getservbyport(port, "udp" if flags & NI_DGRAM else "tcp")
        except OSError:
            serv = str(port)
    return (host, serv)


def socketpair(family=None, type=SOCK_STREAM, proto=0):
    """socketpair([family[, type [, proto]]]) -> (socket object, socket object)

    Two connected socket objects (AF_UNIX where the system has it, else
    AF_INET)."""
    if family is None:
        family = AF_INET if _sys.platform == "win32" else AF_UNIX
    a, b = _zysocket.socketpair(family, type, proto)
    return socket(family, type, proto, a), socket(family, type, proto, b)


def dup(fd):
    """dup(integer) -> integer

    A duplicate of a socket descriptor."""
    return _zysocket.dup(fd)


def close(fd):
    """close(integer) -> None

    Close a socket descriptor."""
    _zysocket.close(fd)


def _swap16(x):
    return ((x & 0xff) << 8) | ((x >> 8) & 0xff)


def _swap32(x):
    return ((x & 0xff) << 24) | ((x & 0xff00) << 8) | ((x >> 8) & 0xff00) | ((x >> 24) & 0xff)


def htons(x):
    """htons(integer) -> integer

    A 16-bit integer from host to network byte order."""
    if x < 0:
        raise OverflowError("htons: can't convert negative Python int to C 16-bit unsigned integer")
    if x > 0xffff:
        raise OverflowError("htons: Python int too large to convert to C 16-bit unsigned integer")
    return _swap16(x) if _sys.byteorder == "little" else x


def ntohs(x):
    """ntohs(integer) -> integer

    A 16-bit integer from network to host byte order."""
    if x < 0:
        raise OverflowError("ntohs: can't convert negative Python int to C 16-bit unsigned integer")
    if x > 0xffff:
        raise OverflowError("ntohs: Python int too large to convert to C 16-bit unsigned integer")
    return _swap16(x) if _sys.byteorder == "little" else x


def htonl(x):
    """htonl(integer) -> integer

    A 32-bit integer from host to network byte order."""
    if x < 0:
        raise OverflowError("can't convert negative value to unsigned int")
    if x > 0xffffffff:
        raise OverflowError("int larger than 32 bits")
    return _swap32(x) if _sys.byteorder == "little" else x


def ntohl(x):
    """ntohl(integer) -> integer

    A 32-bit integer from network to host byte order."""
    if x < 0:
        raise OverflowError("can't convert negative value to unsigned int")
    if x > 0xffffffff:
        raise OverflowError("int larger than 32 bits")
    return _swap32(x) if _sys.byteorder == "little" else x


def inet_aton(ip_string):
    """inet_aton(string) -> bytes giving packed 32-bit IP representation

    An IPv4 address in its text forms (`a.b.c.d`, `a.b.c`, `a.b`, `a`, each
    part decimal, octal or hexadecimal, as the C library's) as 4 bytes."""
    if not isinstance(ip_string, str):
        raise TypeError("inet_aton() argument 1 must be str, not %s" % type(ip_string).__name__)
    parts = ip_string.split(".")
    if not 1 <= len(parts) <= 4:
        raise OSError("illegal IP address string passed to inet_aton")
    nums = []
    for p in parts:
        try:
            if p[:2] in ("0x", "0X"):
                v = int(p[2:], 16) if len(p) > 2 else 0
            elif len(p) > 1 and p[0] == "0":
                v = int(p[1:], 8)
            else:
                v = int(p, 10)
        except ValueError:
            raise OSError("illegal IP address string passed to inet_aton") from None
        if v < 0 or not p:
            raise OSError("illegal IP address string passed to inet_aton")
        nums.append(v)
    last = nums[-1]
    head = nums[:-1]
    for v in head:
        if v > 255:
            raise OSError("illegal IP address string passed to inet_aton")
    if last >= 1 << (8 * (4 - len(head))):
        raise OSError("illegal IP address string passed to inet_aton")
    value = 0
    for i, v in enumerate(head):
        value |= v << (24 - 8 * i)
    value |= last
    return value.to_bytes(4, "big")


def inet_ntoa(packed_ip):
    """inet_ntoa(packed_ip) -> ip_address_string

    The text of a 4-byte packed IPv4 address."""
    packed_ip = _bytes(packed_ip)
    if len(packed_ip) != 4:
        raise OSError("packed IP wrong length for inet_ntoa")
    return "%d.%d.%d.%d" % (packed_ip[0], packed_ip[1], packed_ip[2], packed_ip[3])


def inet_pton(address_family, ip_string):
    """inet_pton(af, ip) -> packed IP address string

    An IP address of the family (AF_INET or AF_INET6) as packed bytes."""
    if address_family != AF_INET and address_family != AF_INET6:
        raise OSError(97, "Address family not supported by protocol")
    r = _zysocket.inet_pton(address_family, ip_string)
    if r is None:
        raise OSError("illegal IP address string passed to inet_pton")
    return r


def inet_ntop(address_family, packed_ip):
    """inet_ntop(af, packed_ip) -> string formatted IP address

    The text of a packed IP address of the family."""
    packed_ip = _bytes(packed_ip)
    if address_family == AF_INET:
        if len(packed_ip) != 4:
            raise ValueError("invalid length of packed IP address string")
    elif address_family == AF_INET6:
        if len(packed_ip) != 16:
            raise ValueError("invalid length of packed IP address string")
    else:
        raise ValueError("unknown address family %d" % address_family)
    return _zysocket.inet_ntop(address_family, packed_ip)

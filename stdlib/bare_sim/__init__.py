"""Pure-Python reference simulator for Zython Core's `bare.*` and `zython.lowlevel`.

Models an SMP bare-metal machine under CPython 3 so unmodified Zython Core
code (`import bare.mem`, `bare.cpu`, `bare.atomic`, `bare.irq`, `bare.boot`,
`bare.alloc`, `bare.cap`, `bare.layout`, `from zython.lowlevel import Ptr, ...`)
can be executed deterministically inside property-based verifiers and unit tests.

Modeled hardware subsystems:
- Flat / sparse physical RAM + MMIO callback hooks (with strict alignment checks
  for `mmio_read*` / `mmio_write*`).
- Multi-core CPU state: MSRs, CR0/CR2/CR3/CR4/CR8, XCR0, PKRU, DR0..DR7,
  FS/GS/KERNEL_GS_BASE, per-CPU slots, RFLAGS, IDT/GDT/TSS/LDT, cycles counter,
  pending interrupt / IPI queues, and local APIC register emulation.
- 4-level / 5-level x86-64 page table walker + per-CPU TLB with PCID tagging
  (`invlpg`, `invpcid`, CR3 switches with bit 63 NOFLUSH semantics).
- Programmable IOMMU translation & fault verifier (DMA domain -> BDF -> IOVA
  page tables, R/W permission checks, fault log).
- Atomic operations + spinlocks + seqlocks + deterministic interleaving hooks.
"""
from __future__ import annotations

import struct
import sys
import threading
import types as pytypes
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional, Tuple


_MASK64 = 0xFFFFFFFFFFFFFFFF
_MASK32 = 0xFFFFFFFF
_MASK16 = 0xFFFF
_MASK8 = 0xFF


def _to_u64(v: Any) -> int:
    if isinstance(v, _SimPtr):
        return v._addr & _MASK64
    return int(v) & _MASK64


def _to_i64(v: int) -> int:
    v &= _MASK64
    return v - (1 << 64) if (v & (1 << 63)) else v


@dataclass
class PageWalkResult:
    present: bool
    phys_addr: int = 0
    writable: bool = False
    user: bool = False
    nx: bool = False
    page_size: int = 4096
    fault_reason: str = ""


@dataclass
class IommuDomain:
    domain_id: int
    root_pt: int = 0
    # Optional software map fallback (iova_page -> (phys_page, read_ok, write_ok))
    mappings: Dict[int, Tuple[int, bool, bool]] = field(default_factory=dict)


@dataclass
class IommuFault:
    bdf: int
    iova: int
    is_write: bool
    reason: str


@dataclass
class CpuState:
    cpu_id: int
    apic_id: int = 0
    cr0: int = 0x80050033
    cr2: int = 0
    cr3: int = 0
    cr4: int = 0x620
    cr8: int = 0
    rflags: int = 0x202
    rsp: int = 0
    xcr0: int = 0x3
    pkru: int = 0
    fs_base: int = 0
    gs_base: int = 0
    kernel_gs_base: int = 0
    tpidr: int = 0
    satp: int = 0
    sctlr: int = 0
    ttbr0: int = 0
    ttbr1: int = 0
    vbar: int = 0
    gdt_base: int = 0
    gdt_limit: int = 0
    idt_base: int = 0
    idt_limit: int = 0
    tr_sel: int = 0
    ldt_sel: int = 0
    irq_enabled: bool = False
    halted: bool = False
    cycles: int = 1000
    msrs: Dict[int, int] = field(default_factory=dict)
    drs: Dict[int, int] = field(default_factory=lambda: {0: 0, 1: 0, 2: 0, 3: 0, 6: 0, 7: 0x400})
    # TLB: (pcid, vpn) -> PageWalkResult
    tlb: Dict[Tuple[int, int], PageWalkResult] = field(default_factory=dict)
    # Pending IRQ vectors delivered via APIC / IPI
    pending_irqs: List[int] = field(default_factory=list)


class SimulatedMachine:
    """Deterministic multi-core bare-metal hardware model for Zython Core."""

    def __init__(
        self,
        ram_size: int = 64 * 1024 * 1024,
        num_cpus: int = 4,
        hhdm_offset: int = 0xFFFF800000000000,
        paging_levels: int = 4,
    ):
        self.ram_size = ram_size
        self.hhdm_offset = hhdm_offset
        self.paging_levels = paging_levels
        self.ram = bytearray(ram_size)
        # Sparse extra regions (e.g. high virtual buffers / MMIO backing pages)
        self.extra_pages: Dict[int, bytearray] = {}
        self.mmio_handlers: List[Tuple[int, int, Callable[..., Any]]] = []
        self.cpus: List[CpuState] = [CpuState(cpu_id=i, apic_id=i) for i in range(num_cpus)]
        self._tls = threading.local()
        self.lock = threading.RLock()
        self.ports: Dict[int, int] = {}
        self.serial_out = bytearray()
        self.panic_handler: Optional[int] = None
        self.boot_arg_val: int = 0
        self.heap_base: int = 0
        self.heap_size: int = 0
        self.heap_used_bytes: int = 0
        self.heap_locked: bool = False
        self.irq_table: Dict[int, Callable[..., Any]] = {}
        self.fn_addrs: Dict[int, Callable[..., Any]] = {}
        self.fn_ids: Dict[int, int] = {}
        self._next_fn_addr: int = 0xFFFFFFFF80100000
        # IOMMU state
        self.iommu_domains: Dict[int, IommuDomain] = {}
        self.bdf_to_domain: Dict[int, int] = {}
        self.iommu_faults: List[IommuFault] = []
        # Deterministic PRNG for rdrand/rdseed
        self._rng_state: int = 0x9E3779B97F4A7C15
        # Limine fake request buffers
        self._limine_slots: Dict[str, int] = {}

    @property
    def current_cpu(self) -> CpuState:
        cid = getattr(self._tls, "cpu_id", 0)
        return self.cpus[cid]

    def switch_cpu(self, cpu_id: int) -> None:
        if cpu_id < 0 or cpu_id >= len(self.cpus):
            raise ValueError(f"invalid cpu_id {cpu_id}")
        self._tls.cpu_id = cpu_id

    # ---- Memory backing ----

    def _phys_of(self, addr: int) -> int:
        addr &= _MASK64
        if self.hhdm_offset and addr >= self.hhdm_offset and (addr - self.hhdm_offset) < self.ram_size:
            return addr - self.hhdm_offset
        return addr

    def register_mmio(self, base: int, size: int, handler: Callable[..., Any]) -> None:
        self.mmio_handlers.append((base & _MASK64, (base + size) & _MASK64, handler))

    def _find_mmio(self, addr: int) -> Optional[Tuple[int, Callable[..., Any]]]:
        a = addr & _MASK64
        for start, end, fn in self.mmio_handlers:
            if start <= a < end:
                return (start, fn)
        return None

    def _read_bytes(self, addr: int, n: int) -> bytes:
        p = self._phys_of(addr)
        if 0 <= p and p + n <= self.ram_size:
            return bytes(self.ram[p : p + n])
        out = bytearray(n)
        for i in range(n):
            a = (p + i) & _MASK64
            if a < self.ram_size:
                out[i] = self.ram[a]
            else:
                pg = a & ~0xFFF
                buf = self.extra_pages.get(pg)
                out[i] = buf[a & 0xFFF] if buf is not None else 0
        return bytes(out)

    def _write_bytes(self, addr: int, data: bytes) -> None:
        p = self._phys_of(addr)
        n = len(data)
        if 0 <= p and p + n <= self.ram_size:
            self.ram[p : p + n] = data
            return
        for i in range(n):
            a = (p + i) & _MASK64
            if a < self.ram_size:
                self.ram[a] = data[i]
            else:
                pg = a & ~0xFFF
                buf = self.extra_pages.get(pg)
                if buf is None:
                    buf = bytearray(4096)
                    self.extra_pages[pg] = buf
                buf[a & 0xFFF] = data[i]

    def read_u(self, addr: int, width: int, strict_align: bool = False) -> int:
        a = _to_u64(addr)
        if strict_align and (a % width) != 0:
            raise ValueError(f"Unaligned MMIO read{width * 8} at 0x{a:x}")
        mm = self._find_mmio(a)
        if mm is not None:
            base, fn = mm
            return int(fn("read", a - base, width, 0)) & ((1 << (width * 8)) - 1)
        raw = self._read_bytes(a, width)
        return int.from_bytes(raw, "little", signed=False)

    def write_u(self, addr: int, width: int, val: int, strict_align: bool = False) -> None:
        a = _to_u64(addr)
        if strict_align and (a % width) != 0:
            raise ValueError(f"Unaligned MMIO write{width * 8} at 0x{a:x}")
        v = _to_u64(val) & ((1 << (width * 8)) - 1)
        mm = self._find_mmio(a)
        if mm is not None:
            base, fn = mm
            fn("write", a - base, width, v)
            return
        self._write_bytes(a, v.to_bytes(width, "little", signed=False))

    # ---- 4/5-level Page Table Walker + PCID TLB ----

    def walk_page_table(self, cr3: int, vaddr: int, levels: Optional[int] = None) -> PageWalkResult:
        lv = levels if levels is not None else self.paging_levels
        pt_phys = cr3 & 0x000FFFFFFFFFF000
        va = vaddr & _MASK64
        writable = True
        user = True
        nx = False

        for level in range(lv, 0, -1):
            shift = 12 + (level - 1) * 9
            idx = (va >> shift) & 0x1FF
            entry = self.read_u(pt_phys + idx * 8, 8)
            if (entry & 1) == 0:
                return PageWalkResult(present=False, fault_reason=f"not-present at L{level}")
            writable = writable and bool(entry & (1 << 1))
            user = user and bool(entry & (1 << 2))
            nx = nx or bool(entry & (1 << 63))
            is_huge = (level in (2, 3)) and bool(entry & (1 << 7))
            if level == 1 or is_huge:
                page_size = 1 << shift
                mask = ~(page_size - 1) & 0x000FFFFFFFFFFFFF
                phys_base = entry & mask
                return PageWalkResult(
                    present=True,
                    phys_addr=phys_base | (va & (page_size - 1)),
                    writable=writable,
                    user=user,
                    nx=nx,
                    page_size=page_size,
                )
            pt_phys = entry & 0x000FFFFFFFFFF000
        return PageWalkResult(present=False, fault_reason="invalid walk")

    def translate(self, vaddr: int, write: bool = False, user: bool = False, execute: bool = False) -> PageWalkResult:
        cpu = self.current_cpu
        pcid = (cpu.cr3 & 0xFFF) if (cpu.cr4 & (1 << 17)) else 0
        vpn = (vaddr & _MASK64) >> 12
        res = cpu.tlb.get((pcid, vpn))
        if res is None:
            res = self.walk_page_table(cpu.cr3, vaddr)
            if res.present:
                cpu.tlb[(pcid, vpn)] = res
        if not res.present:
            cpu.cr2 = vaddr & _MASK64
            return res
        if write and not res.writable:
            cpu.cr2 = vaddr & _MASK64
            return PageWalkResult(present=False, fault_reason="write-protect fault")
        if user and not res.user:
            cpu.cr2 = vaddr & _MASK64
            return PageWalkResult(present=False, fault_reason="supervisor page accessed from user")
        if execute and res.nx:
            cpu.cr2 = vaddr & _MASK64
            return PageWalkResult(present=False, fault_reason="NX execution fault")
        return res

    # ---- IOMMU model ----

    def iommu_create_domain(self, domain_id: int, root_pt: int = 0) -> IommuDomain:
        dom = IommuDomain(domain_id=domain_id, root_pt=root_pt)
        self.iommu_domains[domain_id] = dom
        return dom

    def iommu_attach_bdf(self, bdf: int, domain_id: int) -> None:
        if domain_id not in self.iommu_domains:
            raise KeyError(f"unknown IOMMU domain {domain_id}")
        self.bdf_to_domain[bdf] = domain_id

    def iommu_detach_bdf(self, bdf: int) -> None:
        self.bdf_to_domain.pop(bdf, None)

    def iommu_map(self, domain_id: int, iova: int, phys: int, read_ok: bool = True, write_ok: bool = True) -> None:
        dom = self.iommu_domains[domain_id]
        dom.mappings[iova & ~0xFFF] = (phys & ~0xFFF, read_ok, write_ok)

    def iommu_unmap(self, domain_id: int, iova: int) -> None:
        dom = self.iommu_domains[domain_id]
        dom.mappings.pop(iova & ~0xFFF, None)

    def iommu_dma_access(self, bdf: int, iova: int, size: int, is_write: bool, data: Optional[bytes] = None) -> Optional[bytes]:
        dom_id = self.bdf_to_domain.get(bdf)
        if dom_id is None:
            self.iommu_faults.append(IommuFault(bdf, iova, is_write, "device not attached to IOMMU domain"))
            return None
        dom = self.iommu_domains[dom_id]
        out = bytearray()
        off = 0
        while off < size:
            cur = (iova + off) & _MASK64
            page = cur & ~0xFFF
            in_page = cur & 0xFFF
            chunk = min(size - off, 4096 - in_page)
            ent = dom.mappings.get(page)
            if ent is None and dom.root_pt != 0:
                walk = self.walk_page_table(dom.root_pt, cur, levels=4)
                if walk.present:
                    ent = (walk.phys_addr & ~0xFFF, True, walk.writable)
            if ent is None:
                self.iommu_faults.append(IommuFault(bdf, cur, is_write, "unmapped IOVA"))
                return None
            phys_page, r_ok, w_ok = ent
            if is_write and not w_ok:
                self.iommu_faults.append(IommuFault(bdf, cur, True, "IOMMU write permission denied"))
                return None
            if (not is_write) and not r_ok:
                self.iommu_faults.append(IommuFault(bdf, cur, False, "IOMMU read permission denied"))
                return None
            phys = phys_page + in_page
            if is_write:
                assert data is not None
                self._write_bytes(phys, data[off : off + chunk])
            else:
                out.extend(self._read_bytes(phys, chunk))
            off += chunk
        return b"" if is_write else bytes(out)

    # ---- APIC / IPI delivery ----

    def send_ipi(self, target_cpu: int, vector: int) -> None:
        with self.lock:
            self.cpus[target_cpu].pending_irqs.append(vector & 0xFF)
            self.cpus[target_cpu].halted = False

    def deliver_pending_irqs(self, cpu_id: Optional[int] = None) -> int:
        cid = self.current_cpu.cpu_id if cpu_id is None else cpu_id
        cpu = self.cpus[cid]
        if not cpu.irq_enabled:
            return 0
        delivered = 0
        while cpu.pending_irqs:
            vec = cpu.pending_irqs.pop(0)
            handler = self.irq_table.get(vec)
            if handler is not None:
                prev = self.current_cpu.cpu_id
                self.switch_cpu(cid)
                try:
                    handler()
                finally:
                    self.switch_cpu(prev)
            delivered += 1
        return delivered

    def next_rand64(self) -> int:
        # SplitMix64 deterministic entropy generator
        self._rng_state = (self._rng_state + 0x9E3779B97F4A7C15) & _MASK64
        z = self._rng_state
        z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & _MASK64
        z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & _MASK64
        return (z ^ (z >> 31)) & _MASK64

    def register_fn(self, fn: Callable[..., Any]) -> int:
        fid = id(fn)
        if fid in self.fn_ids:
            return self.fn_ids[fid]
        addr = self._next_fn_addr
        self._next_fn_addr += 16
        self.fn_ids[fid] = addr
        self.fn_addrs[addr] = fn
        return addr


_active_machine: SimulatedMachine = SimulatedMachine()


def get_machine() -> SimulatedMachine:
    return _active_machine


def set_machine(m: SimulatedMachine) -> SimulatedMachine:
    global _active_machine
    _active_machine = m
    return m


# ---- Simulated `zython.lowlevel` ----

_TYPE_WIDTHS = {
    "u8": (1, False), "i8": (1, True),
    "u16": (2, False), "i16": (2, True),
    "u32": (4, False), "i32": (4, True),
    "u64": (8, False), "i64": (8, True),
    "f32": (4, False), "f64": (8, False),
}


class _SimPtr:
    def __init__(self, elem_name: str, addr: int):
        self._elem = elem_name
        self._addr = addr & _MASK64
        self._width, self._signed = _TYPE_WIDTHS.get(elem_name, (8, False))

    def address(self) -> int:
        return self._addr

    def free(self) -> None:
        pass

    def __getitem__(self, idx: int) -> int:
        val = _active_machine.read_u(self._addr + idx * self._width, self._width)
        if self._signed and (val & (1 << (self._width * 8 - 1))):
            val -= 1 << (self._width * 8)
        return val

    def __setitem__(self, idx: int, val: int) -> None:
        _active_machine.write_u(self._addr + idx * self._width, self._width, val)

    def __add__(self, n: int) -> "_SimPtr":
        return _SimPtr(self._elem, self._addr + n * self._width)


class _SimPtrFactory:
    def __init__(self, elem_name: str):
        self._elem = elem_name

    def at(self, addr: int) -> _SimPtr:
        return _SimPtr(self._elem, _to_u64(addr))

    def static(self, count: int) -> _SimPtr:
        m = _active_machine
        w = _TYPE_WIDTHS.get(self._elem, (8, False))[0]
        base = 0x100000 + len(m.extra_pages) * 4096
        need_pages = (count * w + 4095) // 4096
        for i in range(max(1, need_pages)):
            m.extra_pages[base + i * 4096] = bytearray(4096)
        return _SimPtr(self._elem, base)

    def stack(self, count: int, zero: bool = True) -> _SimPtr:
        return self.static(count)

    def __call__(self, addr_or_count: int) -> _SimPtr:
        return _SimPtr(self._elem, _to_u64(addr_or_count))


class _SimPtrMeta:
    def __getitem__(self, ty: Any) -> _SimPtrFactory:
        name = ty if isinstance(ty, str) else getattr(ty, "__name__", str(ty))
        return _SimPtrFactory(name)


class _SimCap:
    def __init__(self, obj_id: int, rights: int):
        self._id = obj_id & _MASK64
        self._rights = rights & _MASK32

    def rights(self) -> int:
        return self._rights

    def has(self, mask: int) -> bool:
        m = mask & _MASK32
        return (self._rights & m) == m

    def derive(self, mask: int) -> "_SimCap":
        return _SimCap(self._id, self._rights & (mask & _MASK32))

    def same(self, other: "_SimCap") -> bool:
        return self._id == other._id


def install(machine: Optional[SimulatedMachine] = None) -> SimulatedMachine:
    """Install simulated `bare.*` and `zython.lowlevel` modules into `sys.modules`."""
    if machine is not None:
        set_machine(machine)
    m = _active_machine

    # ---- zython.lowlevel ----
    zy_pkg = pytypes.ModuleType("zython")
    ll_mod = pytypes.ModuleType("zython.lowlevel")
    ll_mod.Ptr = _SimPtrMeta()
    for tname in _TYPE_WIDTHS:
        setattr(ll_mod, tname, tname)
    ll_mod.sizeof = lambda t: _TYPE_WIDTHS.get(t if isinstance(t, str) else getattr(t, "__name__", ""), (8, False))[0]
    ll_mod.prefetch = lambda _p: None
    ll_mod.free = lambda _p: None
    ll_mod.wrap = lambda v: v
    ll_mod.noalias = lambda fn: fn
    ll_mod.simd = lambda x: x
    zy_pkg.lowlevel = ll_mod

    # ---- bare.mem ----
    mem_mod = pytypes.ModuleType("bare.mem")
    mem_mod.read8 = lambda a: _active_machine.read_u(a, 1)
    mem_mod.read16 = lambda a: _active_machine.read_u(a, 2)
    mem_mod.read32 = lambda a: _active_machine.read_u(a, 4)
    mem_mod.read64 = lambda a: _to_i64(_active_machine.read_u(a, 8))
    mem_mod.write8 = lambda a, v: _active_machine.write_u(a, 1, v)
    mem_mod.write16 = lambda a, v: _active_machine.write_u(a, 2, v)
    mem_mod.write32 = lambda a, v: _active_machine.write_u(a, 4, v)
    mem_mod.write64 = lambda a, v: _active_machine.write_u(a, 8, v)
    mem_mod.mmio_read8 = lambda a: _active_machine.read_u(a, 1, strict_align=True)
    mem_mod.mmio_read16 = lambda a: _active_machine.read_u(a, 2, strict_align=True)
    mem_mod.mmio_read32 = lambda a: _active_machine.read_u(a, 4, strict_align=True)
    mem_mod.mmio_read64 = lambda a: _to_i64(_active_machine.read_u(a, 8, strict_align=True))
    mem_mod.mmio_write8 = lambda a, v: _active_machine.write_u(a, 1, v, strict_align=True)
    mem_mod.mmio_write16 = lambda a, v: _active_machine.write_u(a, 2, v, strict_align=True)
    mem_mod.mmio_write32 = lambda a, v: _active_machine.write_u(a, 4, v, strict_align=True)
    mem_mod.mmio_write64 = lambda a, v: _active_machine.write_u(a, 8, v, strict_align=True)
    mem_mod.copy = lambda dst, src, n: _active_machine._write_bytes(_to_u64(dst), _active_machine._read_bytes(_to_u64(src), int(n)))
    mem_mod.fill = lambda dst, b, n: _active_machine._write_bytes(_to_u64(dst), bytes([int(b) & 0xFF]) * int(n))
    mem_mod.fill32 = lambda dst, val, cnt: _active_machine._write_bytes(_to_u64(dst), (int(val) & _MASK32).to_bytes(4, "little") * int(cnt))
    mem_mod.copy32 = lambda dst, src, cnt: mem_mod.copy(dst, src, int(cnt) * 4)
    mem_mod.zero = lambda dst, n: _active_machine._write_bytes(_to_u64(dst), bytes(int(n)))
    def _mem_cmp(a: int, b: int, n: int) -> int:
        ba = _active_machine._read_bytes(_to_u64(a), int(n))
        bb = _active_machine._read_bytes(_to_u64(b), int(n))
        return -1 if ba < bb else (1 if ba > bb else 0)
    mem_mod.cmp = _mem_cmp
    mem_mod.str_len = lambda s: len(s.encode("utf-8") if isinstance(s, str) else s)
    mem_mod.str_byte = lambda s, i: (s.encode("utf-8") if isinstance(s, str) else s)[int(i)] if 0 <= int(i) < len(s) else 0
    mem_mod.str_addr = lambda s: id(s)

    # ---- bare.cpu ----
    cpu_mod = pytypes.ModuleType("bare.cpu")
    def _halt():
        _active_machine.current_cpu.halted = True
        raise SystemExit(0)
    def _outb(port: int, v: int):
        p = int(port) & _MASK16
        b = int(v) & _MASK8
        _active_machine.ports[p] = b
        if p in (0x3F8, 0xE9):
            _active_machine.serial_out.append(b)
    def _inb(port: int) -> int:
        p = int(port) & _MASK16
        if p == 0x3FD:
            return 0x20  # UART TX empty
        return _active_machine.ports.get(p, 0)
    def _write_cr3(val: int):
        cpu = _active_machine.current_cpu
        v = _to_u64(val)
        noflush = bool(v & (1 << 63)) and bool(cpu.cr4 & (1 << 17))
        cpu.cr3 = v & ~(1 << 63)
        if not noflush:
            pcid = (cpu.cr3 & 0xFFF) if (cpu.cr4 & (1 << 17)) else 0
            cpu.tlb = {k: e for k, e in cpu.tlb.items() if k[0] != pcid}
    def _invlpg(addr: int):
        cpu = _active_machine.current_cpu
        vpn = _to_u64(addr) >> 12
        cpu.tlb = {k: e for k, e in cpu.tlb.items() if k[1] != vpn}
    def _invpcid(kind: int, desc_addr: int):
        cpu = _active_machine.current_cpu
        k = int(kind)
        pcid = _active_machine.read_u(desc_addr, 8) & 0xFFF
        va = _active_machine.read_u(desc_addr + 8, 8)
        if k == 0:
            cpu.tlb.pop((pcid, va >> 12), None)
        elif k == 1:
            cpu.tlb = {tk: e for tk, e in cpu.tlb.items() if tk[0] != pcid}
        else:
            cpu.tlb.clear()
    def _get_percpu_slot(idx: int) -> int:
        base = _active_machine.current_cpu.gs_base
        return _to_i64(_active_machine.read_u(base + int(idx) * 8, 8))
    def _set_percpu_slot(idx: int, val: int) -> None:
        base = _active_machine.current_cpu.gs_base
        _active_machine.write_u(base + int(idx) * 8, 8, val)
    def _set_percpu_base(addr: int) -> None:
        cpu = _active_machine.current_cpu
        cpu.gs_base = _to_u64(addr)
        cpu.kernel_gs_base = 0
        cpu.tpidr = cpu.gs_base
    def _cycles() -> int:
        cpu = _active_machine.current_cpu
        cpu.cycles += 17
        return cpu.cycles

    cpu_mod.halt = _halt
    cpu_mod.pause = lambda: None
    cpu_mod.wait = lambda: _active_machine.deliver_pending_irqs()
    cpu_mod.cli = lambda: setattr(_active_machine.current_cpu, "irq_enabled", False)
    cpu_mod.sti = lambda: setattr(_active_machine.current_cpu, "irq_enabled", True)
    cpu_mod.on_panic = lambda addr: setattr(_active_machine, "panic_handler", _to_u64(addr))
    cpu_mod.outb = _outb
    cpu_mod.outw = lambda p, v: _active_machine.ports.__setitem__(int(p) & _MASK16, int(v) & _MASK16)
    cpu_mod.outl = lambda p, v: _active_machine.ports.__setitem__(int(p) & _MASK16, int(v) & _MASK32)
    cpu_mod.inb = _inb
    cpu_mod.inw = lambda p: _active_machine.ports.get(int(p) & _MASK16, 0) & _MASK16
    cpu_mod.inl = lambda p: _active_machine.ports.get(int(p) & _MASK16, 0) & _MASK32
    cpu_mod.rdmsr = lambda msr: _to_i64(_active_machine.current_cpu.msrs.get(int(msr) & _MASK32, 0))
    cpu_mod.wrmsr = lambda msr, v: _active_machine.current_cpu.msrs.__setitem__(int(msr) & _MASK32, _to_u64(v))
    cpu_mod.read_cr0 = lambda: _to_i64(_active_machine.current_cpu.cr0)
    cpu_mod.write_cr0 = lambda v: setattr(_active_machine.current_cpu, "cr0", _to_u64(v))
    cpu_mod.read_cr2 = lambda: _to_i64(_active_machine.current_cpu.cr2)
    cpu_mod.read_cr3 = lambda: _to_i64(_active_machine.current_cpu.cr3)
    cpu_mod.write_cr3 = _write_cr3
    cpu_mod.read_cr4 = lambda: _to_i64(_active_machine.current_cpu.cr4)
    cpu_mod.write_cr4 = lambda v: setattr(_active_machine.current_cpu, "cr4", _to_u64(v))
    cpu_mod.read_cr8 = lambda: _to_i64(_active_machine.current_cpu.cr8)
    cpu_mod.write_cr8 = lambda v: setattr(_active_machine.current_cpu, "cr8", _to_u64(v))
    cpu_mod.read_rflags = lambda: _to_i64(_active_machine.current_cpu.rflags)
    cpu_mod.read_rsp = lambda: _to_i64(_active_machine.current_cpu.rsp)
    cpu_mod.invlpg = _invlpg
    cpu_mod.invpcid = _invpcid
    cpu_mod.lgdt = lambda b, l: (setattr(_active_machine.current_cpu, "gdt_base", _to_u64(b)), setattr(_active_machine.current_cpu, "gdt_limit", int(l) & _MASK16))
    cpu_mod.reload_segments = lambda cs, ds: None
    cpu_mod.ltr = lambda s: setattr(_active_machine.current_cpu, "tr_sel", int(s) & _MASK16)
    cpu_mod.lldt = lambda s: setattr(_active_machine.current_cpu, "ldt_sel", int(s) & _MASK16)
    cpu_mod.read_gs_base = lambda: _to_i64(_active_machine.current_cpu.gs_base)
    cpu_mod.write_gs_base = lambda v: setattr(_active_machine.current_cpu, "gs_base", _to_u64(v))
    cpu_mod.write_kernel_gs_base = lambda v: setattr(_active_machine.current_cpu, "kernel_gs_base", _to_u64(v))
    cpu_mod.read_fs_base = lambda: _to_i64(_active_machine.current_cpu.fs_base)
    cpu_mod.write_fs_base = lambda v: setattr(_active_machine.current_cpu, "fs_base", _to_u64(v))
    cpu_mod.rdfsbase = cpu_mod.read_fs_base
    cpu_mod.wrfsbase = cpu_mod.write_fs_base
    cpu_mod.rdgsbase = cpu_mod.read_gs_base
    cpu_mod.wrgsbase = cpu_mod.write_gs_base
    def _swapgs():
        c = _active_machine.current_cpu
        c.gs_base, c.kernel_gs_base = c.kernel_gs_base, c.gs_base
    cpu_mod.swapgs = _swapgs
    cpu_mod.stac = lambda: None
    cpu_mod.clac = lambda: None
    cpu_mod.xgetbv = lambda xcr: _to_i64(_active_machine.current_cpu.xcr0) if int(xcr) == 0 else 0
    cpu_mod.xsetbv = lambda xcr, v: setattr(_active_machine.current_cpu, "xcr0", _to_u64(v)) if int(xcr) == 0 else None
    cpu_mod.fxsave = lambda _buf: None
    cpu_mod.fxrstor = lambda _buf: None
    cpu_mod.fninit = lambda: None
    cpu_mod.xsave = lambda _buf, _m: None
    cpu_mod.xsaveopt = lambda _buf, _m: None
    cpu_mod.xsaves = lambda _buf, _m: None
    cpu_mod.xrstor = lambda _buf, _m: None
    cpu_mod.xrstors = lambda _buf, _m: None
    cpu_mod.rdpkru = lambda: _to_i64(_active_machine.current_cpu.pkru)
    cpu_mod.wrpkru = lambda v: setattr(_active_machine.current_cpu, "pkru", int(v) & _MASK32)
    cpu_mod.read_dr = lambda r: _to_i64(_active_machine.current_cpu.drs.get(int(r), 0))
    cpu_mod.write_dr = lambda r, v: _active_machine.current_cpu.drs.__setitem__(int(r), _to_u64(v))
    cpu_mod.rdrand = lambda: _to_i64(_active_machine.next_rand64())
    cpu_mod.rdseed = lambda: _to_i64(_active_machine.next_rand64())
    cpu_mod.clflushopt = lambda _a: None
    cpu_mod.clwb = lambda _a: None
    cpu_mod.cache_flush = lambda _a: None
    cpu_mod.cache_flush_all = lambda: None
    cpu_mod.sysenter_init = lambda cs, esp, eip: (cpu_mod.wrmsr(0x174, cs), cpu_mod.wrmsr(0x175, esp), cpu_mod.wrmsr(0x176, eip))
    cpu_mod.cstar_init = lambda e: cpu_mod.wrmsr(0xC0000083, e)
    cpu_mod.set_percpu_base = _set_percpu_base
    cpu_mod.get_percpu_base = lambda: _to_i64(_active_machine.current_cpu.gs_base)
    cpu_mod.get_percpu_slot = _get_percpu_slot
    cpu_mod.set_percpu_slot = _set_percpu_slot
    cpu_mod.set_percpu_kstack = lambda sp: _set_percpu_slot(0, _to_u64(sp) & ~15)
    cpu_mod.percpu_id = lambda: _get_percpu_slot(5)
    cpu_mod.set_percpu_id = lambda cid: _set_percpu_slot(5, cid)
    cpu_mod.syscall_init_cpu = lambda pc, disp, kcs, ucs, uss: (_set_percpu_base(pc), _set_percpu_slot(2, disp), _set_percpu_slot(3, uss), _set_percpu_slot(4, ucs))
    cpu_mod.syscall_init = lambda disp, kcs, ucs, uss: None
    cpu_mod.cycles = _cycles
    def _cpuid(leaf: int, subleaf: int, out_buf: int):
        lf, sl = int(leaf) & _MASK32, int(subleaf) & _MASK32
        eax = ebx = ecx = edx = 0
        if lf == 0:
            eax = 0x16
        elif lf == 1:
            ecx = (1 << 17) | (1 << 26) | (1 << 27) | (1 << 28) | (1 << 30)  # PCID, XSAVE, OSXSAVE, AVX, RDRAND
            edx = (1 << 0) | (1 << 24) | (1 << 25) | (1 << 26)  # FPU, FXSR, SSE, SSE2
        elif lf == 7 and sl == 0:
            ebx = (1 << 0) | (1 << 7) | (1 << 18) | (1 << 20)  # FSGSBASE, SMEP, RDSEED, SMAP
        elif lf == 0xD and sl == 0:
            eax = 0x7  # XCR0 bits x87|SSE|AVX
            ebx = 832
            ecx = 832
        for i, w in enumerate((eax, ebx, ecx, edx)):
            _active_machine.write_u(out_buf + i * 4, 4, w)
    cpu_mod.cpuid = _cpuid

    # ---- bare.atomic ----
    atom_mod = pytypes.ModuleType("bare.atomic")
    def _aload(p: _SimPtr, order: str = "seq_cst") -> int:
        with _active_machine.lock:
            return p[0]
    def _astore(p: _SimPtr, v: int, order: str = "seq_cst") -> None:
        with _active_machine.lock:
            p[0] = v
    def _afetch_op(op: str, p: _SimPtr, v: int, order: str = "seq_cst") -> int:
        with _active_machine.lock:
            old = p[0]
            if op == "add":
                p[0] = old + v
            elif op == "sub":
                p[0] = old - v
            elif op == "or":
                p[0] = old | v
            elif op == "and":
                p[0] = old & v
            elif op == "xchg":
                p[0] = v
            return old
    def _acas(p: _SimPtr, expected: int, new: int) -> bool:
        with _active_machine.lock:
            if p[0] == expected:
                p[0] = new
                return True
            return False
    def _spin_lock(p: _SimPtr) -> None:
        while not _acas(p, 0, 1):
            pass
    def _spin_unlock(p: _SimPtr) -> None:
        _astore(p, 0, "release")
    atom_mod.load = _aload
    atom_mod.store = _astore
    atom_mod.fetch_add = lambda p, v, order="seq_cst": _afetch_op("add", p, v, order)
    atom_mod.fetch_sub = lambda p, v, order="seq_cst": _afetch_op("sub", p, v, order)
    atom_mod.fetch_or = lambda p, v, order="seq_cst": _afetch_op("or", p, v, order)
    atom_mod.fetch_and = lambda p, v, order="seq_cst": _afetch_op("and", p, v, order)
    atom_mod.exchange = lambda p, v, order="seq_cst": _afetch_op("xchg", p, v, order)
    atom_mod.cas = _acas
    atom_mod.fence = lambda: None
    atom_mod.spin_lock = _spin_lock
    atom_mod.spin_unlock = _spin_unlock
    atom_mod.seq_write_begin = lambda p: _afetch_op("add", p, 1)
    atom_mod.seq_write_end = lambda p: _afetch_op("add", p, 1)
    def _seq_read_begin(p: _SimPtr) -> int:
        while True:
            v = _aload(p, "acquire")
            if (v & 1) == 0:
                return v
    atom_mod.seq_read_begin = _seq_read_begin
    atom_mod.seq_read_retry = lambda p, start: _aload(p, "acquire") != start

    # ---- bare.irq ----
    irq_mod = pytypes.ModuleType("bare.irq")
    irq_mod.handler = lambda fn: fn
    irq_mod.address = lambda fn: _active_machine.register_fn(fn)
    def _set_gate(idt: int, vec: int, handler_addr: int, ist: int = 0, dpl: int = 0):
        fn = _active_machine.fn_addrs.get(_to_u64(handler_addr))
        if fn is not None:
            _active_machine.irq_table[int(vec) & 0xFF] = fn
    irq_mod.set_gate = lambda idt, v, h: _set_gate(idt, v, h)
    irq_mod.set_gate_ex = _set_gate
    irq_mod.load_idt = lambda base, entries: (
        setattr(_active_machine.current_cpu, "idt_base", _to_u64(base)),
        setattr(_active_machine.current_cpu, "idt_limit", int(entries) * 16 - 1),
    )
    irq_mod.enable = cpu_mod.sti
    irq_mod.disable = cpu_mod.cli

    # ---- bare.boot ----
    boot_mod = pytypes.ModuleType("bare.boot")
    boot_mod.boot_arg = lambda: _to_i64(_active_machine.boot_arg_val)
    boot_mod.section = lambda _name: (lambda x: x)
    boot_mod.limine_base_revision = lambda rev=3: 0
    for req_name in ("framebuffer", "memmap", "hhdm", "rsdp", "kernel_address", "module", "mp"):
        def _mk(k: str):
            def _get() -> int:
                return _active_machine._limine_slots.get(k, 0)
            return _get
        setattr(boot_mod, f"limine_{req_name}", _mk(req_name))

    # ---- bare.cap ----
    cap_mod = pytypes.ModuleType("bare.cap")
    cap_mod.Cap = _SimCap
    cap_mod.mint = lambda obj_id, rights: _SimCap(obj_id, rights)

    # ---- bare.layout ----
    layout_mod = pytypes.ModuleType("bare.layout")
    layout_mod.packed = lambda cls: cls
    layout_mod.c_layout = lambda cls: cls
    layout_mod.c_union = lambda cls: cls
    layout_mod.Aligned = lambda _n: (lambda cls: cls)
    layout_mod.sizeof = ll_mod.sizeof
    layout_mod.offsetof = lambda _c, _f: 0

    # ---- bare.alloc ----
    # Load the actual Zython stdlib `_ext/bare/alloc.py` directly on top of our
    # simulated `bare.mem`, `bare.atomic`, and `zython.lowlevel`!
    bare_pkg = pytypes.ModuleType("bare")
    bare_pkg.mem = mem_mod
    bare_pkg.cpu = cpu_mod
    bare_pkg.atomic = atom_mod
    bare_pkg.irq = irq_mod
    bare_pkg.boot = boot_mod
    bare_pkg.cap = cap_mod
    bare_pkg.layout = layout_mod

    sys.modules["zython"] = zy_pkg
    sys.modules["zython.lowlevel"] = ll_mod
    sys.modules["bare"] = bare_pkg
    sys.modules["bare.mem"] = mem_mod
    sys.modules["bare.cpu"] = cpu_mod
    sys.modules["bare.atomic"] = atom_mod
    sys.modules["bare.irq"] = irq_mod
    sys.modules["bare.boot"] = boot_mod
    sys.modules["bare.cap"] = cap_mod
    sys.modules["bare.layout"] = layout_mod

    alloc_mod = pytypes.ModuleType("bare.alloc")
    alloc_mod.noalloc = lambda fn: fn
    alloc_mod.nothrow = lambda fn: fn
    alloc_mod.boot_init = lambda fn: fn
    def _set_heap(base: int, size: int):
        _active_machine.heap_base = _to_u64(base)
        _active_machine.heap_size = int(size)
        _active_machine.heap_used_bytes = 0
        _active_machine.heap_locked = False
    alloc_mod.set_heap = _set_heap
    alloc_mod.lock_heap = lambda: setattr(_active_machine, "heap_locked", True)
    alloc_mod.heap_used = lambda: _active_machine.heap_used_bytes
    # Execute the real `stdlib/_ext/bare/alloc.py` inside `alloc_mod.__dict__`
    # so Arena/Pages/Buddy/PerCpuPageCache/Slab run identically to Zython Core!
    import os
    alloc_src = os.path.join(os.path.dirname(os.path.dirname(__file__)), "_ext", "bare", "alloc.py")
    if os.path.exists(alloc_src):
        with open(alloc_src, "r", encoding="utf-8") as fh:
            exec(compile(fh.read(), alloc_src, "exec"), alloc_mod.__dict__)
    bare_pkg.alloc = alloc_mod
    sys.modules["bare.alloc"] = alloc_mod
    return m

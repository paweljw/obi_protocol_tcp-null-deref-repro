# OBI eBPF NULL-deref repro (7.0.0-22)

Boots the suspect kernel — `linux-image-unsigned-7.0.0-22-generic`
7.0.0-22.22 (Ubuntu resolute amd64) — in a qemu microVM, runs OBI's real
eBPF programs against toy load generators, and captures the full oops on a
serial console to file. virtme-ng/vmtest shape: initramfs-only boot, no
root disk, `panic_on_oops=1`, `-serial file:oops.log`.

The field bug oopses after 40 min–24 h under real traffic; this harness
reproduces it in seconds–minutes. The captured artifact is a KASAN report
showing a NULL-pointer dereference inside OBI's BPF programs.

## How to run

1. Clone this repo into the `repro/` subdirectory of an OBI checkout:

   ```sh
   git clone --depth 1 --branch v0.10.0 \
     https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation.git
   cd opentelemetry-ebpf-instrumentation
   git clone https://github.com/paweljw/obi_protocol_tcp-null-deref-repro.git repro
   cd repro
   ```

2. Fetch the suspect kernel and build the initramfs:

   ```sh
   ./fetch-kernel.sh     # ~186 MB: image + modules debs, extracts kernel/vmlinuz
   ./mkinitramfs.sh      # builds payloads + OBI from this checkout, packs cpio
   ```

3. Run the repro:

   ```sh
   ./run.sh obi-tls      # OBI + TLS hammer; reproduces the NULL-deref in ~seconds
   ```

   `run.sh` exits 0 when the oops lands in `oops-obi-tls.log`.

## KASAN mode

To get a clean source-level report instead of a raw page fault, build a
KASAN kernel and rerun:

```sh
# on the same Linux box (takes ~30-60 min)
sudo apt install build-essential flex bison libelf-dev libssl-dev bc dwarves libdw-dev

./build-kasan-kernel.sh   # clones v7.0, enables KASAN inline, builds bzImage

KERNEL=kernel/kasan-vmlinuz MEM=4G ./run.sh obi-tls
```

Everything else (initramfs, payloads, serial capture) is unchanged. KASAN
wants more memory; 4 G is comfortable.

## What the harness does

`qemu -kernel vmlinuz -initrd initramfs.cpio.gz -append "console=ttyS0
panic_on_oops=1 panic=10 scenario=<s>"`. The kernel runs `/init` (busybox
ash) from the initramfs; it mounts proc/sys/devtmpfs/bpffs, brings up
loopback, and dispatches on `scenario=`. OBI scenarios start `/obi/obi`
with a config that instruments `/load/*`, then start the payload.
`panic=10` reboots the guest after a panic, restarting the payload —
unattended looping until it oopses.

## Scenario matrix

| scenario    | OBI | load                          | exercises                                                        |
|-------------|-----|-------------------------------|------------------------------------------------------------------|
| `none`      | no  | none                          | control: stock kernel, no eBPF — must never oops                 |
| `tls`       | no  | tlshammer                     | control: TLS load alone                                          |
| `tcp`       | no  | tcphammer                     | control: plain TCP load alone                                    |
| `fork`      | no  | forkhammer                    | control: fork/exec churn alone                                   |
| `obi-fork`  | yes | forkhammer                    | **primary suspect**: fork/exec churn in a traced process        |
| `obi-tcp`   | yes | tcphammer                     | generic TCP kprobe path: targets `obi_protocol_tcp`              |
| `obi-churn` | yes | tlshammer respawned every 4 s | attach/detach churn                                              |
| `obi-tls`   | yes | tlshammer                     | baseline: OBI uprobes + steady TLS, no fork                      |
| `obi-signal`| yes | tlshammer + 200x SIGURG/s     | signal pressure on a traced process                              |

Controls first, then OBI scenarios in order of suspicion. A repro is any
`Oops:` / `BUG:` / panic marker in the serial log; `run.sh` detects it,
keeps the full capture, and exits 0.

## Findings so far

On the stock Ubuntu kernel, `obi-tls` and `obi-fork` reproduce NULL-pointer
dereferences inside OBI's eBPF programs. Two distinct programs crash:

- `obi_protocol_tcp` (generictracer, reached via SSL uprobe path)
- `obi_uprobe_roundTripReturn` (gotracer, HTTP round-trip return)

The KASAN build shows the crash as `KASAN: user-memory-access in
bpf_obj_memcpy` with the stack ending in `__uprobe_perf_func` →
`uprobe_dispatcher` → `exit_to_user_mode_loop` → `exc_int3`.

## Knobs

All env vars, read by the scripts:

- `run.sh`: `SCENARIO KERNEL INITRD MEM CPUS TIMEOUT SERIAL_LOG PANIC_SECS`
- `fetch-kernel.sh`: `KVER UPSTREAM FLAVOR ARCH POOL OUTDIR WITH_MODULES`
- `mkinitramfs.sh`: `BUSYBOX BUSYBOX_URL OUT REBUILD_OBI`
- `build-kasan-kernel.sh`: `KVER KERNEL_SRC KERNEL_CONFIG OUTDIR`
- Payloads: `PORT CLIENTS` (tlshammer/forkhammer/tcphammer), `FORK_RATE` (forkhammer), `PAYLOAD` (tcphammer bytes)

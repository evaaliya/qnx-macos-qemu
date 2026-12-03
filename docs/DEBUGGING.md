# Part 3: debug a program with gdb

[Part 2](TUTORIAL.md) builds a program and runs it on the guest. This part runs it under `gdb`: it stops the program at a line, shows variables, and finds where a crash happens.

Checked on 2026-12-01 on Apple Silicon with Docker Desktop. Not checked on Colima or on an Intel Mac.

## How the pieces connect

```text
qnx-build container          Mac                  QEMU guest
ntoaarch64-gdb ──▶ host.docker.internal:8000 ──▶ 127.0.0.1:8000 ──▶ qconn :8000 ──▶ your program
```

- `ntoaarch64-gdb` is part of the Linux host tools, so it runs in the `qnx-build` container.
- `qconn` already runs on the guest and listens on port 8000, its default. `run.sh` forwards that port to `127.0.0.1:8000` on the Mac. If you started the guest with `QNX_QCONN_PORT`, use that port instead of 8000 in the commands on this page.
- Inside the container, `localhost` is the container itself. `host.docker.internal` is the name Docker Desktop gives the Mac.

## 1. Check the connection

```bash
docker exec qnx-build bash -c 'timeout 3 bash -c "</dev/tcp/host.docker.internal/8000" && echo OK || echo FAIL'
```

It prints `OK`. The same command with `localhost` prints `Connection refused` and `FAIL`, because nothing listens on port 8000 inside the container.

## 2. Build with debug information

The Makefile that `./scripts/new-project.sh` writes compiles with `-g -O0`. `-g` adds line numbers and variable names; `-O0` keeps the compiler from removing or reordering variables. After `./scripts/run-on-qnx.sh ~/qnxprojects/NAME` the compile line is `qcc -Vgcc_ntoaarch64le -Wall -g -O0 -o NAME main.c`, and `break main` answers `Breakpoint 1 at 0x7dc: file main.c, line 5.` The script copies the program to `/tmp/NAME` on the guest.

A project created before 2026-12-02 compiles without `-g`. Then `gdb` knows only addresses: `break main` answers `Breakpoint 1 at 0x7dc`, and `next` answers `which has no line number information`. `file` still says `with debug_info`; that information comes from the QNX startup code, not from `main.c`. Add the flags to such a project (replace `NAME` with its name):

```bash
sed -i '' 's/-Wall -o/-Wall -g -O0 -o/' ~/qnxprojects/NAME/Makefile
```

## 3. Find a crash

Create a project and a program that crashes on purpose. The loop runs three times, but the list has two words and a `NULL`:

```bash
./scripts/new-project.sh crash
```

```bash
cat > ~/qnxprojects/crash/main.c <<'EOF'
#include <stdio.h>
#include <string.h>

static int count_letters(const char *text)
{
    int n = 0;
    for (size_t k = 0; k < strlen(text); k++) {
        if (text[k] != ' ')
            n++;
    }
    return n;
}

int main(void)
{
    const char *words[] = { "hello", "qnx", NULL };

    for (int i = 0; i < 3; i++) {
        printf("%s: %d letters\n", words[i], count_letters(words[i]));
    }
    return 0;
}
EOF
```

Without `gdb`:

```text
$ ./scripts/run-on-qnx.sh ~/qnxprojects/crash
...
==> Running /tmp/crash on the guest
Memory fault (core dumped)
```

The two lines printed before the crash are missing. The output goes through `ssh`, not a terminal, so `printf` buffers it, and the buffer is lost when the process dies.

Under `gdb`:

```bash
docker exec -it qnx-build bash -lc 'source ~/qnx800/qnxsdp-env.sh && cd ~/qnxprojects/crash && ntoaarch64-gdb ./crash'
```

The first line to look for is `Reading symbols from ./crash...`. If it says `./crash: No such file or directory`, the build failed, and `run` would start the old `/tmp/crash` that is still on the guest.

The session, with the commands typed after `(gdb)`:

```text
(gdb) target qnx host.docker.internal:8000
Remote debugging using host.docker.internal:8000
MsgNak received - resending
Remote target is little-endian
(gdb) set nto-executable /tmp/crash
(gdb) run
Starting program: /home/<user>/qnxprojects/crash/crash
Remote: /tmp/crash
[New pid 32595970 tid 1]
hello: 5 letters
qnx: 3 letters

Program received signal SIGSEGV, Segmentation fault.
__generic_strlen () at /builds/workspace/QNXOS_805/build_aarch64/lib/c/string/aarch64/strlen.S:147
(gdb) bt
#0  __generic_strlen () at /builds/workspace/QNXOS_805/build_aarch64/lib/c/string/aarch64/strlen.S:147
#1  0x00000000100c0934 in count_letters (text=0x0) at main.c:8
#2  0x00000000100c09bc in main () at main.c:22
(gdb) up
#1  0x00000000100c0934 in count_letters (text=0x0) at main.c:8
8           for (size_t k = 0; k < strlen(text); k++) {
(gdb) print text
$1 = 0x0
(gdb) up
#2  0x00000000100c09bc in main () at main.c:22
22              printf("%s: %d letters\n", words[i], count_letters(words[i]));
(gdb) print i
$2 = 2
(gdb) quit
```

How to read it: the crash is inside `strlen`, which `count_letters` called with `text` equal to `0x0` at `main.c:8`, which `main` called at `main.c:22` when `i` was 2. The bug is in `main`: the loop goes one step past the last word. The fix is `for (int i = 0; words[i] != NULL; i++)`; after it, `run-on-qnx.sh` prints both lines and no `Memory fault`.

Under `gdb` the lines before the crash are printed, because the program's output goes to a pseudo-terminal (`devc-pty` on the guest).

`MsgNak received - resending` appeared on every connection in these runs and did not affect the session.

## gdb commands used here

| Command | What it does |
|---|---|
| `target qnx host.docker.internal:8000` | connect to `qconn` on the guest |
| `set nto-executable /tmp/NAME` | which program on the guest to start |
| `break main` | stop at the start of `main` |
| `run` | start the program |
| `next` | run one line |
| `info locals` | show local variables |
| `print VAR` | show one value |
| `bt` | show the chain of calls that led here |
| `up` | move one level up that chain |
| `continue` | run to the end or the next stop |
| `quit` | leave `gdb` |

## References

- [`gdb` in the QNX SDP 8.0 Utilities Reference](https://www.qnx.com/developers/docs/8.0/com.qnx.doc.neutrino.utilities/topic/g/gdb.html)
- [`qconn` in the QNX SDP 8.0 Utilities Reference](https://www.qnx.com/developers/docs/8.0/com.qnx.doc.neutrino.utilities/topic/q/qconn.html)

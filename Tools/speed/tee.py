#!/usr/bin/env python3
import signal
import subprocess
import sys
import time


def main():
    trace = open(sys.argv[1], "w")
    child = subprocess.Popen(sys.argv[2:], stdout=subprocess.PIPE, text=True, bufsize=1)
    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(number, lambda received, _frame: child.send_signal(received))
    trace.write(f"{time.time():.3f}\t#spawned\n")
    for line in child.stdout:
        trace.write(f"{time.time():.3f}\t{line}")
        trace.flush()
        sys.stdout.write(line)
        sys.stdout.flush()
    sys.exit(child.wait())


if __name__ == "__main__":
    main()

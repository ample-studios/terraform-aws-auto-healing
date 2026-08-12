"""Manual testing aid — NOT part of the module or its automated tests.

Run this on a monitored EC2 instance to spike CPU past ec2_cpu_threshold
for long enough (ec2_cpu_evaluation_periods * ec2_cpu_period) to trip the
alarm, then watch the instance reboot and a "Healing action logged" entry
appear in the Lambda's CloudWatch Logs / the module's dashboard.

    python3 cpu_stress_test.py --minutes 10
"""

import argparse
import multiprocessing
import time


def burn_cpu():
    while True:
        pass


def stress_test(duration_minutes: float):
    cpu_count = multiprocessing.cpu_count()
    print(f"Starting CPU stress test for {duration_minutes} minute(s) across {cpu_count} core(s)")

    processes = [multiprocessing.Process(target=burn_cpu) for _ in range(cpu_count)]
    for i, p in enumerate(processes):
        p.start()
        print(f"Started stress process {i + 1}/{cpu_count}")

    try:
        time.sleep(duration_minutes * 60)
    finally:
        for p in processes:
            p.terminate()
            p.join()

    print("CPU stress test completed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--minutes", type=float, default=10, help="Duration to sustain high CPU for")
    args = parser.parse_args()
    stress_test(args.minutes)

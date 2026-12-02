#!/bin/sh
# The agent of the GIF docs/review.gif (FAKE_AGENT_HOOK of
# scripts/fake-agent.sh).  It runs in the folder of the agent: it fixes
# monthly_total in report.py, adds test_report.py and prints the answer.
cat >/dev/null
sed -i 's/^    return total - sum(r.amount for r in refunds)$/    return total/' report.py
cat >test_report.py <<'PY'
from collections import namedtuple

from report import monthly_total

Line = namedtuple("Line", "amount")


def test_refund_counts_once():
    assert monthly_total([Line(100)], [Line(40)]) == 60
PY
printf 'Fixed: a refund was subtracted twice in monthly_total. Added a test case.\n'

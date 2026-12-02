#!/bin/sh
# The answers of the fake agent in the GIF scene plan (scripts/gif-plan.el).
# fake-agent.sh runs it as FAKE_AGENT_HOOK: the prompt comes on stdin,
# and the output is the answer.  The prompt of the card "Add a CSV
# export" makes 3 cards with the real script toko-card ($GIF_TOKO_CARD).
# The prompt of a step gets a short answer for that step.
set -eu
prompt=$(cat)
card() {
  "$GIF_TOKO_CARD" add --title "$1" --tags "$2" >/dev/null
  # The cards come one at a time on the board.
  sleep 0.5
}
case $prompt in
  "Add a CSV export"*)
    card "1. Write the CSV writer" agent-pi <<'BODY'
File: csv_writer.py.
Write the invoices of a month as CSV rows.
BODY
    card "2. Add the Export button" agent-pi <<'BODY'
File: templates/invoices.html.
The button downloads the CSV file of the month.
BODY
    card "3. Test the export" agent-claude <<'BODY'
File: tests/test_export.py.
Export March, then compare the file with the invoices.
BODY
    echo "I put a plan of 3 steps on the board. Check the cards, then press E to send each one."
    ;;
  "1. Write the CSV writer"*) echo "Done: csv_writer.py writes the invoices." ;;
  "2. Add the Export button"*) echo "Done: the Export button downloads invoices-2026-03.csv." ;;
  "3. Test the export"*) echo "Done: test_export.py passes (12 invoices, 12 rows)." ;;
esac

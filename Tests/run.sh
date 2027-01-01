#!/bin/bash
# Tests the app off screen, with pictures of a saved desktop: ./run.sh [words the test must contain]
# Nothing shows on screen. Pictures and details go to .build. Takes a few minutes.
set -uo pipefail
cd "$(dirname "$0")"
[ -d Pictures/desk ] || { echo "Pictures is missing. It holds private pictures, so it isn't in the history."; exit 1; }
mkdir -p .build
app=$(find ../Sources -name '*.swift' ! -name main.swift)
for t in Styles Break; do
  [ -x .build/$t ] && [ -z "$(find ../Sources $t *.sh -newer .build/$t)" ] && continue
  rm -f .build/$t
  swiftc -O -wmo -swift-version 5 -module-name "Test$t" $app $t/*.swift -o ".build/$t" 2> ".build/$t-build.txt" || { grep error: ".build/$t-build.txt"; echo "FAILED $t doesn't build"; exit 1; } &
done
wait; [ -x .build/Styles ] && [ -x .build/Break ] || exit 1

one() {   # runs one test and prints its verdict
  log=".build/$(echo "$*" | tr ' ' '-').txt"
  ./.build/$* > "$log" 2>&1; code=$?
  if grep -q "scene freed: false" "$log"; then code=2; fi
  if [ "$1" = Break ] && ! grep -qE "scene freed|simulated" "$log"; then code=3; fi
  if [ $code = 0 ]; then echo "ok      $*"; else echo "FAILED  $*"; grep -E "FAILED|rror" "$log"; exit 1; fi
}
export -f one
grep -i -- "${*:-.}" <<T | xargs -P 2 -I{} bash -c 'one {}'
Styles menu
Styles safety
Styles tilt
Styles message
Styles hint
Styles intro
Styles ball 1352 878
Styles ball 2560 1440
Styles ball 3440 1440
Styles paper icons fold 3 0.6,0.8,1.1
Styles paper icons pop 14 1,3.6,5.5
Styles paper icons empty 9 7.55,8.5
Styles paper icons throw 5 1.7,4.5
Styles paper light tip 9 3.5,8.5
Styles paper big pop 8 1,3.6,5.5
Styles melt icons tilt 9 1,3,8
Styles melt light none 8 2,7.5,8.7,9.3,10,10.4
Styles melt light flip 7 3.4,4.5,6.9
Styles melt big slap 1.2 1.2,1.6,2.5,3.3
Styles melt icons slap 6 3.95,4.1,4.25,4.5
Styles hole icons slap 14 3,8,13
Styles hole light none 8 2,7
Styles hole icons end 58 41,43.5,47,57.5
Styles pixels icons clicks 7 0.7,2.5,4.3,5.4
Styles pixels big slap 5 2.5,4.4
Styles pixels light tilt 6 1.5,5.5
Styles pixels light dig 16 6,13.5,15.9
Break dock shots=5,10 end=15.6
Break left shots=9 end=9.5
Break right shots=9 end=9.5
Break drag shots=7 end=9.5
Break jolt shots=8 end=9
Break guest shots=6.4,12.9,13.3,16.5 end=17.5
Break items shots=4.2,5,8 end=18.3
Break leak
T
code=$?
[ $code = 0 ] && echo "All passed." || echo "Something failed; see .build."
exit $code

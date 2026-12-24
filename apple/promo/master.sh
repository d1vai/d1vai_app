#!/bin/bash
J=$(ffmpeg -hide_banner -i $1 -af loudnorm=I=$3:TP=-1.2:LRA=11:print_format=json -f null - 2>&1 | sed -n '/^{/,/^}/p'); get(){ echo "$J" | python3 -c "import json,sys;print(json.load(sys.stdin)['$1'])"; }
ffmpeg -v error -y -i $1 -af "loudnorm=I=$3:TP=-1.2:LRA=11:measured_I=$(get input_i):measured_TP=$(get input_tp):measured_LRA=$(get input_lra):measured_thresh=$(get input_thresh):offset=$(get target_offset):linear=true" -ar 48000 $2
ffmpeg -hide_banner -i $2 -af ebur128=peak=true -f null - 2>&1 | tail -12 | grep -E "I:|LRA:|Peak:" | tr '\n' ' '; echo

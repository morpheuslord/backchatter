#!/bin/sh
# pcscd finds the reader, reader.py uses it. If either stops, the container stops and Docker starts it again.
mkdir -p /run/pcscd
pcscd --foreground --disable-polkit &
pid=$!
trap 'kill $pid' TERM INT
sleep 1
python -u /app/reader.py &
wait -n 2>/dev/null || while kill -0 $pid && kill -0 $!; do sleep 2; done

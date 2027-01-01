#!/bin/sh
# pcscd finds the reader, reader.py uses it. If either stops, the container stops and Docker starts it again.
export REDIS_URL="${REDIS_URL:-redis://:$(cat /secrets/redis/redis)@redis:6379/0}"
mkdir -p /run/pcscd
pcscd --foreground --disable-polkit &
pid=$!
trap 'kill $pid' TERM INT
sleep 1
python -u /app/reader.py &
wait -n 2>/dev/null || while kill -0 $pid && kill -0 $!; do sleep 2; done

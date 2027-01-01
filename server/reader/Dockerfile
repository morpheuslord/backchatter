# Talks to a USB NFC reader (PC/SC). It needs root inside the container for the USB device, and reaches only Redis.
FROM python:3.13-slim-trixie
RUN apt-get update && apt-get install -y --no-install-recommends pcscd libccid gcc swig libpcsclite-dev libc6-dev \
 && pip install --no-cache-dir pyscard==2.3.2 redis==8.2.1 \
 && python -m pip uninstall -qy pip \
 && apt-get purge -y gcc swig libc6-dev && apt-get autoremove -y && rm -rf /var/lib/apt/lists/*
COPY reader.py start.sh /app/
CMD ["sh", "/app/start.sh"]

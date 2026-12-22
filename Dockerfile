# syntax=docker/dockerfile:1
# UltraStar Deluxe in a container, streamed with Sunshine so an Apple TV
# (Moonlight app) can display and control it. See docker/README.md.

############################ build stage ############################
FROM ubuntu:22.04 AS build
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      git automake autoconf make gcc g++ pkg-config fpc \
      libsdl2-dev libsdl2-image-dev libavformat-dev libavcodec-dev \
      libavutil-dev libswresample-dev libswscale-dev libsqlite3-dev \
      libfreetype6-dev portaudio19-dev libportmidi-dev liblua5.3-dev \
      libgl1-mesa-dev libglu1-mesa-dev ca-certificates \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY . .
RUN ./autogen.sh && ./configure --without-opencv --without-portaudio && make -j"$(nproc)"

########################### runtime stage ###########################
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl x11-utils xvfb openbox pulseaudio alsa-utils \
      libsdl2-2.0-0 libsdl2-image-2.0-0 libavformat58 libavcodec58 \
      libavutil56 libswresample3 libswscale5 libsqlite3-0 libfreetype6 \
      libportmidi0 python3 python3-aiohttp python3-evdev python3-xlib openssl \
      intel-media-va-driver vainfo liblua5.3-0 libgl1 libglu1-mesa \
      libgl1-mesa-dri fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*

# Sunshine = game-streaming host that Moonlight (incl. the tvOS app) talks to.
# Installed from the project's apt repository (release file names change).
RUN apt-get update && apt-get install -y --no-install-recommends gnupg apt-transport-https \
    && curl -1sLf 'https://dl.cloudsmith.io/public/lizardbyte/stable/cfg/setup/bash.deb.sh' | bash \
    && apt-get install -y --no-install-recommends sunshine \
    && rm -rf /var/lib/apt/lists/*

RUN useradd -m -s /bin/bash usdx
COPY --from=build /src/game /opt/usdx
COPY docker/mics /opt/mics
COPY remote /opt/remote
COPY docker/inputbridge /opt/inputbridge
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY docker/ini_set.py /opt/ini_set.py
RUN chmod 755 /usr/local/bin/entrypoint.sh && chmod 644 /opt/ini_set.py && chmod -R a+rX /opt/mics /opt/remote /opt/inputbridge && chmod 755 /opt/remote/run-queue.sh \
    && mkdir -p /tmp/.X11-unix && chmod 1777 /tmp/.X11-unix \
    && mkdir -p /songs /data && chown -R usdx:usdx /opt/usdx /songs /data

USER usdx
WORKDIR /opt/usdx
VOLUME ["/songs", "/data"]
# 8443 = phone microphone page. Sunshine web UI (pairing PIN) is on https 47990.
EXPOSE 80/tcp 8080/tcp 8443/tcp 47984/tcp 47989/tcp 47990/tcp 48010/tcp 47998-48000/udp 48002/udp
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

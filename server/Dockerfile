FROM node:24.22.3-alpine
# How deploy/tidy.sh tells Watcher's old images from other projects' on the VPS.
LABEL dev.abhiman.app=watcher
# A user of its own, which owns the data folder on the VPS. deploy.sh checks no account there
# has this uid.
RUN addgroup -S -g 10001 watcher && adduser -S -D -H -u 10001 -G watcher watcher
WORKDIR /app
COPY package.json ./
COPY src ./src
# DNS lookups use libuv's thread pool, and a slow resolver could otherwise fill its four threads.
ENV NODE_ENV=production NODE_NO_WARNINGS=1 UV_THREADPOOL_SIZE=16
# What was built (deploy.ps1: the release and the commit), which the service reports. Last, so
# a new commit doesn't rebuild the layers above.
ARG WATCHER_BUILD=unknown
LABEL dev.abhiman.build=$WATCHER_BUILD
ENV WATCHER_BUILD=$WATCHER_BUILD
USER 10001:10001
HEALTHCHECK --interval=30s --timeout=5s CMD wget -qO- http://127.0.0.1:8100/v1/health || exit 1
CMD ["node", "src/main.js"]

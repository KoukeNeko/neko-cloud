# Cross-compiles on the build machine's own platform, so arm64 images don't need emulation.
FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS build
ARG TARGETOS TARGETARCH VERSION=dev
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -ldflags="-s -w -X main.version=$VERSION" -o /nekod .

FROM alpine:3.22 AS updater
RUN apk add --no-cache ca-certificates docker-cli docker-cli-compose
COPY --from=build /nekod /usr/local/bin/nekod
ENTRYPOINT ["nekod", "update-agent"]

FROM alpine:3.22
RUN apk add --no-cache ffmpeg tzdata ca-certificates && mkdir -p /media
COPY --from=build /nekod /usr/local/bin/nekod
# /data: thumbnails, place names and other caches. /media: your folders, added as libraries in the setup page.
ENV NEKO_LISTEN=:8080 NEKO_DATA=/data NEKO_MEDIA_ROOT=/media
VOLUME /data
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s CMD wget -qO- http://127.0.0.1:8080/api/health >/dev/null || exit 1
ENTRYPOINT ["nekod"]

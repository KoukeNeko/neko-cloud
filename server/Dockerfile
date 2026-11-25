FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /nekod .

FROM alpine:3.22
RUN apk add --no-cache ffmpeg tzdata ca-certificates
COPY --from=build /nekod /usr/local/bin/nekod
ENV NEKO_LISTEN=:8080 NEKO_DATA=/data
VOLUME /data
EXPOSE 8080
ENTRYPOINT ["nekod"]

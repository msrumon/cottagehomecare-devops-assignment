FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine3.25 AS build
WORKDIR /root

COPY app/go.mod app/go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download

COPY app/*.go ./
ARG VERSION=dev
ARG TARGETOS
ARG TARGETARCH
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} \
    go build -trimpath -ldflags="-s -w -X main.version=${VERSION}" -o /root/app .

FROM scratch

ARG VERSION=dev
ARG REVISION=unknown
ARG CREATED=unknown
LABEL org.opencontainers.image.title="cottagehomecare-devops-assignment" \
      org.opencontainers.image.description="Small Go web service for the DevOps assessment" \
      org.opencontainers.image.source="https://github.com/msrumon/cottagehomecare-devops-assignment" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.created="${CREATED}" \
      org.opencontainers.image.licenses="MIT"

COPY --from=build /root/app /home/app
USER 10001:10001
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 CMD ["/home/app", "--healthcheck"]
ENTRYPOINT ["/home/app"]
# syntax=docker/dockerfile:1.10
#
# Build:  docker build -t checkout:dev app/       (context = app/, where this file lives)
# CI builds linux/arm64 natively on an arm64 runner (Graviton nodes in EKS).
# Base images are pinned by digest; Dependabot/Renovate bumps them (SECURITY.md).

# ---- build stage --------------------------------------------------------------
# $BUILDPLATFORM: the compiler runs natively; Go cross-compiles for $TARGETARCH,
# so a multi-arch build never needs QEMU.
FROM --platform=$BUILDPLATFORM golang:1.27-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS build

ARG TARGETOS
ARG TARGETARCH
ARG VERSION=dev
ARG COMMIT=unknown

WORKDIR /src

# Dependencies first: this layer is cached until go.mod/go.sum change.
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download && go mod verify

COPY *.go ./
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH \
    go build -trimpath -ldflags="-s -w -X main.version=${VERSION} -X main.commit=${COMMIT}" \
      -o /out/checkout .

# ---- runtime stage --------------------------------------------------------------
# distroless/static: no shell, no package manager, CA certs and tzdata only.
# Fewer packages = fewer CVEs for the Trivy gate and no tools for an attacker.
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5

ARG VERSION=dev
ARG COMMIT=unknown
LABEL org.opencontainers.image.title="checkout" \
      org.opencontainers.image.source="https://github.com/dimitrius-cy/zenith-platform" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${COMMIT}"

COPY --from=build /out/checkout /checkout

# 65532 = "nonroot" in distroless; Kubernetes enforces runAsNonRoot as well.
USER 65532:65532
EXPOSE 8080

# For plain `docker run`; Kubernetes uses its own probes (/healthz, /readyz).
HEALTHCHECK --interval=10s --timeout=3s --retries=3 CMD ["/checkout", "-healthcheck"]

ENTRYPOINT ["/checkout"]

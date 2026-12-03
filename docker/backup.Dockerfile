# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# The backup and restore services' image: python for scripts/ (mounted at run time) plus a checksum-pinned age.
# Built natively per architecture like the server image (no QEMU); docs/ci.md, backup-image.

# python:3.13-slim, pinned by digest alone so the tag cannot disagree with it.
ARG PYTHON=python@sha256:ae14d4ce8771606477a81446e7ef429edd6762305fc50c84507c1041fa8285d1

# One fetch stage per architecture, because ADD --checksum takes a literal digest.
FROM ${PYTHON} AS age-amd64
ADD --checksum=sha256:63d2f666efd5456eff86c956449ecb322f2b6eb6c5a5af4714ebb318650867cd \
    https://github.com/FiloSottile/age/releases/download/v1.4.0/age-v1.4.0-linux-amd64.tar.gz /age.tar.gz

FROM ${PYTHON} AS age-arm64
ADD --checksum=sha256:2d6f8a8c3eb30f365103993601a71fce71e57eeccf6a4c43c42192f899eab436 \
    https://github.com/FiloSottile/age/releases/download/v1.4.0/age-v1.4.0-linux-arm64.tar.gz /age.tar.gz

FROM age-${TARGETARCH} AS age
RUN mkdir /out && tar -xzf /age.tar.gz -C /out --strip-components=1 age/age age/age-keygen

FROM ${PYTHON}
COPY --from=age /out/age /out/age-keygen /usr/local/bin/
ENV PYTHONDONTWRITEBYTECODE=1
# Unprivileged unless the compose service asks for root, as backup and restore do (with dropped capabilities).
USER 65532:65532

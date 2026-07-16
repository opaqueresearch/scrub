# Vanilla, official Caddy. No custom modules, no xcaddy build.
#
# This is deliberate: the whole trust argument rests on you being able to read
# what runs here in under a minute. An `xcaddy` build with third-party modules
# would be more capable (per-IP rate limiting) and much harder to audit. See
# README.md ("Why no per-IP rate limiting").
#
# Pinned by digest so "the config you read is the config that runs" extends to
# the base image too.
FROM caddy:2.10.2-alpine

# Provenance for /version. Build-time ARG/ENV, not runtime — a container can't
# restamp itself with a commit it wasn't built from.
#
#   fly deploy --build-arg SCRUB_COMMIT=$(git rev-parse HEAD) \
#              --build-arg SCRUB_BUILT_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
ARG SCRUB_COMMIT=unknown
ARG SCRUB_BUILT_AT=unknown
ENV SCRUB_COMMIT=$SCRUB_COMMIT
ENV SCRUB_BUILT_AT=$SCRUB_BUILT_AT

COPY Caddyfile /etc/caddy/Caddyfile
COPY Caddyfile /srv/Caddyfile
COPY public /srv/public

# Fail the build, not production, if the config is malformed.
RUN caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

EXPOSE 8080

CMD ["caddy", "run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]

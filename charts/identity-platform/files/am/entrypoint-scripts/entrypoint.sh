#!/bin/sh
# The AM entrypoint wrapper, shared by the Debian and Alpine image lines.
# Both image lines resolve FORGEROCK_HOME to /home/forgerock (the alpine
# images bake it; the Debian images set nothing, so the default below
# applies there). Runs via the chart's platform.amShell (sh in both modes),
# so the shebang is informational only.

# Base64 encode secret generate provisioned secrets if enabled
if [ -n "${SECRET_GENERATOR_AM_ENV_SECRETS}" ] ; then
    echo "updating env vars..."
    # echo can interpret backslash escapes (dash stops at \c)
    # and adds a newline. Encode the exact secret bytes without line wrapping.
    AM_AUTHENTICATION_SHARED_SECRET=$(printf '%s' "${AM_AUTHENTICATION_SHARED_SECRET}" | base64 | tr -d '\n')
    AM_SESSION_STATELESS_ENCRYPTION_KEY=$(printf '%s' "${AM_SESSION_STATELESS_ENCRYPTION_KEY}" | base64 | tr -d '\n')
    AM_SESSION_STATELESS_SIGNING_KEY=$(printf '%s' "${AM_SESSION_STATELESS_SIGNING_KEY}" | base64 | tr -d '\n')
    AM_SELFSERVICE_LEGACY_CONFIRMATION_EMAIL_LINK_SIGNING_KEY=$(printf '%s' "${AM_SELFSERVICE_LEGACY_CONFIRMATION_EMAIL_LINK_SIGNING_KEY}" | base64 | tr -d '\n')
fi

# Copy in the default boot.json to ensure container starts up correctly after a container restart
cp "${FORGEROCK_HOME:-/home/forgerock}/openam/default-boot.json" "${FORGEROCK_HOME:-/home/forgerock}/openam/config/boot.json"

# Run upstream docker-entrypoint.sh
"${FORGEROCK_HOME:-/home/forgerock}/docker-entrypoint.sh"

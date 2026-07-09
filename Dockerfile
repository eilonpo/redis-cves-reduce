FROM redis:7-bookworm

USER root

# Apply all available Debian security patches
RUN apt-get update && \
    apt-get upgrade -y && \
    rm -rf /var/lib/apt/lists/* /var/cache/apt

# Remove packages not needed for Redis runtime
RUN apt-get remove --purge --autoremove --allow-remove-essential -y \
        perl-base \
        gzip \
        gpgv \
        apt \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt

USER redis

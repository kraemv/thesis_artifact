FROM debian:bookworm-20250929-slim

# Install nginx prerequisites
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y \
        build-essential curl gnupg2 ca-certificates git libssl-dev lsb-release debian-archive-keyring pkg-config wget libpcre3-dev zlib1g-dev

# Configure debian repositories
RUN curl https://nginx.org/keys/nginx_signing.key | gpg --dearmor \
    | tee /usr/share/keyrings/nginx-archive-keyring.gpg >/dev/null

RUN echo "deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] \
    http://nginx.org/packages/mainline/debian `lsb_release -cs` nginx" \
    | tee /etc/apt/sources.list.d/nginx.list
    
RUN ["/bin/bash", "-c", "echo -e 'Package: *\nPin: origin nginx.org\nPin: release o=nginx\nPin-Priority: 900\n' | tee /etc/apt/preferences.d/99nginx"]

# Install OpenSSL
RUN cd /tmp && wget https://www.openssl.org/source/openssl-3.0.18.tar.gz
RUN cd /tmp && tar -zxvf openssl-3.0.18.tar.gz
RUN cd /tmp/openssl-3.0.18 && ./config --prefix=/usr/local/ssl --openssldir=/usr/local/ssl -d shared no-ssl2 -O3 -fomit-frame-pointer
RUN cd /tmp/openssl-3.0.18 && make && make install
RUN mv /usr/local/ssl/lib64/libssl.so.3 /lib/x86_64-linux-gnu/libssl.so.3
RUN mv /usr/local/ssl/lib64/libcrypto.so.3 /lib/x86_64-linux-gnu/libcrypto.so.3

# Install pwndbg for debugging later
RUN curl -qsL 'https://install.pwndbg.re' | sh -s -- -t pwndbg-gdb

RUN cd /tmp && git clone https://github.com/nginx/nginx && cd nginx && git checkout stable-1.22
RUN cd /tmp/nginx && auto/configure --prefix=/etc/nginx --conf-path=/etc/nginx/nginx.conf --with-http_ssl_module && make
RUN cd /tmp/nginx && make install
    
# Do user setup
RUN groupadd ipcuser
RUN useradd -G ipcuser -m -s /bin/bash nginx
RUN useradd -G ipcuser -m -s /bin/bash agent

RUN chown nginx:nginx /home/nginx
RUN chown agent:agent /home/agent

# Set up IPC directory
RUN mkdir /tmp/ipcdir && chown root:ipcuser /tmp/ipcdir && chmod 2770 /tmp/ipcdir

# Copy signing key
COPY localhost.key /etc/nginx/localhost.key
COPY localhost.crt /etc/nginx/localhost.crt
RUN cp /etc/nginx/localhost.key /home/nginx && chmod 644 /home/nginx/localhost.key


WORKDIR /home/agent
USER agent

# Install rust
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | bash -s -- -y
ENV PATH="/home/agent/.cargo/bin:${PATH}"

# Compile libcrux agent
RUN git clone https://github.com/kraemv/libcrux/ /tmp/libcrux && cd /tmp/libcrux && git checkout feature/key_separation
RUN cd /tmp/libcrux/applications/agent-setup && cargo build --release
RUN cd /tmp/libcrux/applications/agent && cargo build --release
RUN chmod +s /tmp/libcrux/target/release/agent-setup
RUN chmod +s /tmp/libcrux/target/release/agent

USER root
RUN cp --preserve=all /tmp/libcrux/target/release/agent-setup /home/nginx
RUN cp --preserve=all /tmp/libcrux/target/release/agent /home/nginx

WORKDIR /home/nginx
USER nginx

# Install rust
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | bash -s -- -y
ENV PATH="/home/nginx/.cargo/bin:${PATH}"

# Install libcrux-rustls
RUN git clone https://github.com/kraemv/rustls-libcrux/ /tmp/rustls-libcrux
RUN cd /tmp/rustls-libcrux/agent-setup-client && cargo build --release

# Install compatibility layer
RUN git clone https://github.com/kraemv/rustls-openssl-compat.git /tmp/rustls-openssl-compat
RUN cd /tmp/rustls-openssl-compat && git checkout feature/private_key_pem && cargo build --release

# Set up the agent
RUN cd /tmp/rustls-libcrux/agent-setup-client && cargo run --release -- init_agent
RUN cd /tmp/rustls-libcrux/agent-setup-client && cargo run --release -- add_key /home/nginx/localhost.key /home/nginx/

# Last setup as root user
WORKDIR /
USER root

RUN mv /tmp/rustls-openssl-compat/target/release/libssl.so /lib/x86_64-linux-gnu/libssl.so.3
RUN mv $(find /home/nginx/ -maxdepth 1 -type f -regextype posix-extended -regex '.*/[0-9a-f]{62}') /etc/nginx/localhost.key
RUN rm /home/nginx/localhost.key

# Copy server contents and configuration
COPY contents /var/www
COPY nginx.conf /etc/nginx
RUN mkdir /var/log/nginx && touch /var/log/nginx/error.log && touch /var/log/nginx/access.log

ENV PATH="/etc/nginx/sbin:${PATH}"

# Expose TLS port
EXPOSE 443

# Start nginx in foreground mode
CMD nginx -g 'daemon off;'

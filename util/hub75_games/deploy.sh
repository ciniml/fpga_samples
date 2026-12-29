#!/bin/sh
# Builds static (musl) binaries for the exhibit host's CPU and installs them:
#   ./deploy.sh [host]             (default deltaflyer.local) over ssh
#   ./deploy.sh --bundle [arch]    (default aarch64) a tar.gz to carry to a
#                                  host out of reach (USB stick...)
# x86_64 (the booth mini PC) and aarch64 (Raspberry Pi 3 / 4, 64-bit OS): the
# CPU is asked over ssh. Everything goes to ~/exhibit/hub75_games, where
# tools/install.sh then installs the gamepad udev rule (sudo, only when it is
# missing or old) and the systemd user service hub75-arcade
# (tools/hub75-arcade.service: bin/arcade, starts at boot) and restarts it.
set -e
cd "$(dirname "$0")"
if [ "$1" = --bundle ]; then
    host= arch=${2:-aarch64}
else
    host=${1:-deltaflyer.local} arch=$(ssh "$host" uname -m)
fi
case $arch in
    x86_64) target=x86_64-unknown-linux-musl ;;
    aarch64) target=aarch64-unknown-linux-musl ;;
    *) echo "$arch is not supported (x86_64 / aarch64)"; exit 1 ;;
esac
cargo build --release --offline --target $target
# what goes to ~/exhibit/hub75_games (arcade.env there is the host's own)
stage=target/$target/exhibit/hub75_games
mkdir -p $stage/bin
bins=$(ls src/bin | sed "s/\.rs$//")
(cd target/$target/release && cp $bins "$OLDPWD/$stage/bin/")
cp README.md tools/install.sh tools/hub75-arcade.service tools/70-gamepad.rules $stage/
if [ -z "$host" ]; then
    tar czf target/hub75_games-$arch.tar.gz -C target/$target/exhibit hub75_games
    echo "target/hub75_games-$arch.tar.gz: on the host,"
    echo "  mkdir -p ~/exhibit && tar xzf hub75_games-$arch.tar.gz -C ~/exhibit && ~/exhibit/hub75_games/install.sh"
    exit
fi
ssh "$host" mkdir -p exhibit/hub75_games
rsync -a $stage/ "$host:exhibit/hub75_games/"
# a terminal for the sudo password (udev rule, linger)
ssh -t "$host" exhibit/hub75_games/install.sh

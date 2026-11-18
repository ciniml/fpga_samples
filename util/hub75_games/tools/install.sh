#!/bin/sh
# Run on the exhibit host from ~/exhibit/hub75_games (deploy.sh copies it
# there and runs it over ssh; from a bundle made by ./deploy.sh --bundle:
#   mkdir -p ~/exhibit && tar xzf hub75_games-aarch64.tar.gz -C ~/exhibit &&
#   ~/exhibit/hub75_games/install.sh
# ). Installs the gamepad udev rule when it is missing or old (asks for the
# sudo password then), the systemd user service hub75-arcade (enabled, linger
# on: it starts at boot) and restarts it.
set -e
cd "$(dirname "$0")"
if [ "$(pwd -P)" != "$(cd ~/exhibit/hub75_games 2>/dev/null && pwd -P)" ]; then
    echo "put this in ~/exhibit/hub75_games (the service runs from there)"
    exit 1
fi
rules=/etc/udev/rules.d/70-gamepad.rules
if ! cmp -s 70-gamepad.rules $rules; then
    echo "installing $rules (sudo)"
    sudo install -m 644 70-gamepad.rules $rules
    sudo udevadm control --reload
    sudo udevadm trigger --action=add --subsystem-match=input
    echo "a controller plugged in now may need replugging"
fi
mkdir -p ~/.config/systemd/user
cp hub75-arcade.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable -q hub75-arcade.service
systemctl --user restart hub75-arcade.service
if [ "$(loginctl show-user "$USER" -p Linger --value)" != yes ]; then
    loginctl enable-linger 2>/dev/null || sudo loginctl enable-linger "$USER" ||
        echo "linger is off: the arcade starts only after a login"
fi
echo "installed on $(hostname) ($(uname -m)), hub75-arcade restarted"

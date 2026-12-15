# lidguard

My MacBook thought the lid was closed at 96°. The hinge angle was still right, so I used it to get the screen, keyboard and trackpad working again.

```sh
git clone https://github.com/teddytennant/lidguard.git
cd lidguard
make install
```

Only tested on a 2021 16-inch MacBook Pro (`MacBookPro18,1`) running macOS 27.0.1. It uses private APIs and disables sleep while the lid is open. The display and input fixes start at login, so keep another way to log in after a reboot.

For automatic sleep, plug in and run `./sleep-test` at the Mac first. If it wakes when you open the lid, `make enable-sleep` requests sleep after five closed readings on AC. It sets a backup wake for one minute later, even if the lid stays shut. `make disable-sleep` turns this off.

`make uninstall` removes the services and re-enables sleep.

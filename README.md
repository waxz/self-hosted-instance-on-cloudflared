# bash_scripts
scripts to setup v2ray, gost and openlist on Ubuntu(aws vps or koyeb) and Windows.

# Notice
This project heavily relies on [JSONBIN](https://github.com/waxz/json-bin).
Please deploy it first.

## Prepare
#### JSONBIN VARS

```bash
cp .vars.example .vars
```
Modify `.vars` according to your needs.


#### Install and launch

```bash
sudo ./launch.sh                               # menu
sudo ./launch.sh proxy ttyd                    # install, start and enable at boot
sudo ./launch.sh --protocol=trojan proxy       # choose the proxy protocol
sudo ./launch.sh --no-start --all              # enable everything from the next boot
sudo ./launch.sh --disable ttyd                # remove from boot
./launch.sh --dry-run openlist                 # check settings only
./launch.sh --help                             # all components and options
```

Each run adds to what is already enabled. Set `TOR_EXIT_CHOICE` (0-20) to pick the Tor exit country without a prompt.


## openlist

### server on Ubuntu

All jobs will run at startup.
You can also run script manually.
Admin password is set to `JSONBINKEY` in `.vars`.

```bash
sudo -E ./setup_openlist.sh
```

#### webdav endpoint
```
https://<JSONBINURL>/_forward/<JSONBINOPENLISTPATH>/<JSONBINV2RAYPATH>/urlsplit/dav
```

### raidrive on Windows
[clients for webdav](https://doc.oplist.org/guide/advanced/webdav#client-software)

[raidrive](https://www.raidrive.com/)

![raidrive-webdav](assets/raidrive-webdav.png)


## open-webui

```bash
./setup_openwebui.sh

```



## v2ray


### v2ray on Ubuntu

```bash
sudo -E bash ./setup_v2ray_vless.sh                  # VLESS + WebSocket (default, also run at boot)
sudo -E bash ./setup_v2ray.sh                        # VMess + WebSocket
sudo -E PROTOCOL=trojan bash ./setup_v2ray_vless.sh  # Trojan + WebSocket
```

Set `PROTOCOL` (`vless`, `vmess`, `trojan`) and `TRANSPORT` (`ws`, `httpupgrade`) in `.vars` to choose what runs at boot.
`httpupgrade` needs Xray and a client that supports it.

The proxy runs as `nobody`, and clients cannot reach the server's own loopback, private network or cloud metadata addresses.
Cron checks every 5 minutes and rebuilds it (new link, re-uploaded) if the proxy or tunnel has died; run `sudo ./launch.sh --disable proxy` before stopping it on purpose.

### tor on Ubuntu

```bash
sudo -E bash ./setup_tor.sh
```

### setup v2ray over tor

```bash
sudo -E bash ./setup_v2ray_outbound.sh tor
```



### v2ray subscription
```
https://<JSONBINURL>/<JSONBINV2RAYPATH>/?key=<JSONBINKEY>&q=sub
```

### ttyd

```bash
sudo -E bash ./setup_ttyd.sh 
```

visit your jsonbin domain
```
https://<JSONBINURL>/<JSONBINAWSTTYDPATH>/?key=<JSONBINKEY>&redirect=1
```


## windows

### v2raya
```shell
./download_v2raya.ps1

./run_v2ray.ps1
```

### gost
Set `GOST_PASSWORD` (16+ URL-safe characters, e.g. `openssl rand -hex 24`) to the same value on the server and the client.
The server scripts read it from the environment or `/home/ubuntu/.bashrc`.

```shell
./proxy_gost_cf.ps1
```

### Reference

#### cron
https://askubuntu.com/questions/2368/how-do-i-set-up-a-cron-job
https://stackoverflow.com/questions/10193788/restarting-cron-after-changing-crontab-file
https://unix.stackexchange.com/questions/458713/how-are-files-under-etc-cron-d-used
https://askubuntu.com/questions/1216322/error-bad-username-while-reading-etc-crontab
https://unix.stackexchange.com/questions/67940/cron-ignores-variables-defined-in-bashrc-and-bash-profile
https://stackoverflow.com/questions/9733338/remove-first-and-last-quote-from-a-variable

ERROR (Missing newline before EOF, this crontab file will be ignored)
https://cronitor.io/guides/missing-newline-before-eof

# rmontgomery429

Personal configuration files, server setup playbooks, and system maintenance utilities.

## System Cleanup (`cleanup.rb`)

Archives items from `~/Desktop`, `~/Downloads`, and `~/Documents` into `~/Archives/YYYY-MM-DD/`. Compresses archives older than 30 days. Logs to `~/Library/Logs/cleanup.log`.

```bash
# Sets up the hourly cron job (if not already installed) and runs cleanup
make cleanup

# Or setup/remove the cron job explicitly
make setup-crontab
make uninstall-crontab
```

*Note: On macOS, `/usr/sbin/cron` requires Full Disk Access in **System Settings > Privacy & Security > Full Disk Access** for background runs.*

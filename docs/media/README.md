# Media

Screenshots and recordings referenced by the main README go here. The
directory ships empty on purpose — captures are more useful from someone
running this on their own hardware than from a staged demo.

Expected filenames, so the README picks them up without edits:

| File | What it should show |
|---|---|
| `install.gif` | the installer running end to end |
| `wazuh-dashboard.png` | Wazuh alert overview with real agents reporting |
| `thehive-case.png` | a TheHive case with observables and analyzer results |
| `grafana-overview.png` | the provisioned SOC Overview board with data in it |
| `shuffle-workflow.png` | a workflow: alert in, enrich, decide, act |

---

## Recording the install

[asciinema](https://asciinema.org) captures a terminal as text, so the
result is a few kilobytes rather than a few megabytes, and the output stays
selectable.

```bash
# Record
asciinema rec docs/media/install.cast \
  --title "One Click Open Source SOC - full install" \
  --idle-time-limit 2 \
  --command "sudo ./install.sh -y"

# Convert to GIF
npm install -g @asciinema/agg   # or: cargo install --git https://github.com/asciinema/agg
agg --font-size 16 --theme monokai docs/media/install.cast docs/media/install.gif
```

`--idle-time-limit 2` collapses the long silent stretches while images pull.
Without it you get eleven minutes of a progress bar.

### Before you record

The installer writes real credentials to the terminal summary and to
`credentials.txt`. Before publishing a recording:

- run it on a throwaway host, or
- `--profile core` on a scratch VM you will destroy, and
- watch the final summary frame for anything that should not be public

`.cast` files are plain JSON. Open it and grep for your own passwords before
uploading. This is easy to forget and impossible to un-publish.

---

## Screenshots

Keep them consistent so the README table does not look assembled from four
different machines:

- 1440px wide, light theme, browser chrome cropped out
- a lab hostname, not a real one — `soc.lab` or `10.0.0.x`
- redact agent names, IPs and any real indicator
- PNG, and run them through `oxipng -o4` or `pngquant` before committing

Four screenshots at 1440px are about 1.5 MB. That is acceptable in a repo
this size; a 20 MB uncompressed set is not.

# start.sh fix for the Koyeb ComfyUI image

This folder holds a new `start.sh` for the `mrg-gif/koyeb` repo. Claude can only read that repo, so you apply it yourself.

## Why

On 2026-12-06 the A6000 deployment spent 24 minutes downloading about 140 GB of models before ComfyUI opened port 8188. It passed Koyeb's health check at 27 minutes. Koyeb stops any deployment that isn't healthy within 30 minutes, so a slightly slower download would have failed even with a machine.

## What changed

- While models download, a small placeholder listens on port 8188. Koyeb's TCP health check passes within a minute, so the 30-minute limit no longer matters.
- The placeholder answers every request with `503` and plain text such as `ComfyUI is not running yet: downloading models (5/12): qwen3vl_32b_minimax_h3_bf16.safetensors`. If you open the pod's `apps.mistral.run` address during startup, you see how far it got.
- The site checks a pod with `/system_stats` and counts only a `200` as ready, so it still treats the pod as down and fails over, as it does today. Its status page reads `/queue` as JSON, and plain text makes that read fail, so the pod doesn't show as an idle, working server.
- When the downloads finish, the script stops the placeholder and starts ComfyUI on the same port, exactly as before.
- If the script dies before ComfyUI starts, it takes the placeholder down too, so the health check fails and Koyeb restarts the instance instead of serving a 503 forever.
- The model list, the download commands and the ComfyUI command are unchanged. See `start.sh.diff`: 68 lines added, 1 changed.

## Things to know

- **Keep the health check's restart window above 3 minutes.** ComfyUI takes about 1.5 minutes to load its custom nodes after the placeholder stops, and the TCP check fails during that time. Your current setting (grace 900 s, interval 200 s, restart limit 10) is fine. The older H100 setting (45 s x 3 = about 2 min) is cutting it close.
- **Redeploying a running service now has downtime.** Koyeb switches to a new deployment once it's healthy, and with the placeholder that happens about a minute in, not when ComfyUI is ready. So a running ComfyUI is stopped while the new one is still downloading. Before, the old one kept serving until the new one was really up. This doesn't matter while the service is paused or failing, which is how it has been.
- **It doesn't help when Koyeb has no free card.** The H100 deployments never got a machine at all, so this script never ran there.

## Applying it

1. Open `start.sh` in the `mrg-gif/koyeb` repo on GitHub and click the pencil (Edit).
2. Select everything in the editor, delete it, and paste the contents of `start.sh` from this folder.
3. Commit to `main`.
4. In the Koyeb control panel, redeploy the `koyeb` service. If it redeploys on every push, the commit starts a redeploy by itself.

## Checking it worked

- Within a few minutes of the machine starting, the service shows **Healthy** in Koyeb, and the pod's address answers `ComfyUI is not running yet: downloading models (...)`.
- The logs show `placeholder answering 503 on port 8188 while models download`, then the downloads, then `model dir ready, starting ComfyUI...`.
- About 25 minutes in, the address shows the ComfyUI page and the site sees the pod as ready.
- Or run the checker: `py check.py --service koyeb` in `F:\Website\tools\koyeb checker`.

## Test

`test_start.sh` runs the new script locally with stand-ins for the downloads and for ComfyUI. Run it with Git Bash; it needs port 8188 free.

```
bash test_start.sh
```

It checks that the placeholder answers 503 with progress during the downloads, that `/queue` isn't JSON, that ComfyUI takes over the port and answers 200, that all 12 models and the LoRA step run, and that stopping the script closes the port. All 10 checks passed on 2026-12-06.

`start.sh.original` is the copy of the repo's `start.sh`, taken on 2026-12-06, that this was made from. If the repo's `start.sh` has changed since, compare it with this copy before pasting, so you don't undo a newer change.

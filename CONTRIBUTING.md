# Contributing

Bug reports, test results from other GPUs and new profiles are welcome.

## Reporting a problem

Open an issue with:

- the profile and the exact command
- the output of `./start.sh <profile> --check`
- the end of the relevant log from `/workspace/vast-serve/run/` on the instance

**Remove private details first:** IP addresses, instance IDs, API keys, SSH keys and prompts. `--check` prints the
instance's address, and logs can contain private data too. If you post an API key by mistake, delete the key on
vast.ai's [Keys page](https://cloud.vast.ai/manage-keys/) right away. Editing the issue isn't enough.

## Making a change

Run these before you open a pull request. They don't need a GPU or a vast.ai account:

```bash
shellcheck -S warning ./*.sh remote/*.sh tests/test.sh
tests/test.sh
```

- **Never run the real `./stop.sh` as a test.** It stops your instance. `tests/test.sh` uses a fake vast CLI.
- Say what you tested on real hardware, with the GPUs, RAM, profile and context size. Say what you didn't test too.
- For a new profile, see [Adding a model](README.md#adding-a-model).

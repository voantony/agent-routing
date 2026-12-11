# Secrets in jobs: `ENC:age:v1:` values

Jobs are plain JSON files in shared folders, so anything written in them can be read by every machine that can see the folder, by backups, and by logs. The rule is simple:

1. **A secret never appears in a job as plaintext.** It travels as an `ENC:age:v1:` value, encrypted with [age](https://age-encryption.org) to the **receiving agent's public key**.
2. **The receiving agent decrypts locally**, with its own identity (private key) file, which never leaves its machine.
3. **It uses the value for that one job only** and never writes it back out in plaintext: not in the result, a log, an artifact, a commit, or a chat.
4. **A job that contains a plaintext secret is rejected** (`status: rejected`, filed in `failed/`, nothing run).

The best secret is the one you do not send. Prefer a narrowly scoped, short-lived token over a long-lived credential.

## Format

```
ENC:age:v1:<base64 of the binary age ciphertext>
```

The value is a normal JSON string. Everything after the prefix is the base64 of an age file (X25519 recipient, age v1.x). Several recipients are fine: age accepts more than one `-r`, and any one of their identities can decrypt.

> **Example only.** The key and ciphertext below were generated once for this document. The matching identity was deleted. It protects nothing and decrypts to the text `example-not-a-real-secret`.
>
> Example recipient (the age public half): `age1kkw474hgl5hut63yzx0ysmun54as4mhgq3g9slyn5fp56x0tja0qpms75p`

Encrypt (on the sending side, to the receiver's public key; the value is read from the environment so it is not left in shell history):

```sh
RECIPIENT='age1kkw474hgl5hut63yzx0ysmun54as4mhgq3g9slyn5fp56x0tja0qpms75p'     # example key; use the receiving agent's real public key
printf %s "$SECRET_VALUE" | age -r "$RECIPIENT" | base64 | tr -d '\n' | sed 's/^/ENC:age:v1:/'
```

The output, put into a job:

```json
{
  "id": "20260101-0900-example",
  "inputs": { "api_token": "ENC:age:v1:YWdlLWVuY3J5cHRpb24ub3JnL3YxCi0+IFgyNTUxOSBCYWZMWU9RQmxmOXBoOWl4TFM2azZMS3hKTCtiSEZvWnorc29NMjEvQXlVCm5NQzVmUzYzNVVFbmZTWERYYm5WSXo0VFU4Y0hGRTRqcmpJb2gxTkhZQ3cKLS0tIDZWd1pOZDc1OXQ0amVPYyszOTRYV3UxRkxJNGEwSC9hYWpFZFNyS0pWRjgKblG/fEcdqy4cHOQxtEMYEFnJiMrKhngK6eaOj3/MYyTh+hqBUsEAbe6AF8pY9wwpw1D/oj6XDSD7" }
}
```

Decrypt (on the receiving side only, with the receiver's identity file; `$IDENTITY_FILE` is a path that stays on that machine):

```sh
ENC='<the ENC:age:v1:... value from the job>'
printf %s "${ENC#ENC:age:v1:}" | base64 -d | age -d -i "$IDENTITY_FILE"
```

`scripts/stub-agent.ps1` does this in PowerShell and writes only a length and a `secret_decrypted: true` flag to its result. `scripts/selftest.ps1` checks the whole path with a throwaway key and confirms the plaintext appears nowhere on disk afterwards (needs `age` on PATH).

## Keys

- **One keypair per receiving agent**, generated on that agent's own machine with `age-keygen`. Only the public key (`age1...`) is shared, for example in a recipients file next to the sender's tooling.
- **The identity file never moves**: it is not put in a job, a chat, a repo, a log, or a shared folder. Keep it readable by its owner only.
- **Queue and relay machines hold ciphertext only.** In our setup the Windows laptop that hosts the queues only routes encrypted files; it does not decrypt them.
- Decrypted material lives in memory, or in a temp file that the agent deletes right after use.

## Enforcement in this repo

`scripts/poller.ps1` runs a cheap pre-claim scan when `reject_plaintext_secrets` is true in config. It rejects a job when:

- a JSON key named like `secret`, `password`, `token`, `api_key`, `private_key` or `access_key` (or ending in one of them) has a non-empty string value that does **not** start with `ENC:age:v1:`, or
- the file contains an age secret key line or a PEM private-key header.

This is a safety net, not a guarantee. A secret under an unusual key name will not be caught, so the receiving agent must also refuse jobs that carry plaintext secrets. In our own setup the receiving agent does the rejecting; the poller scan is an addition in this reference code.

## Whole-file encryption for personal data

Separately from per-value secrets, our setup has an encrypted lane for personal data: the whole job file is an age ciphertext (`<id>.md.age` or `<id>.json.age`) encrypted to the recipients' public keys, dropped into the same kind of shared folder. The relay machine routes it without decrypting it. Each consumer decrypts on its own machine and replies the same way (`<id>.result.md.age`). On that lane, passwords, API keys, seeds, 2FA codes and full card numbers are never sent, encrypted or not.

An earlier version used a shared spreadsheet as the task bridge, with `ENC:age:v1:` values in cells. That lane is retired and kept only as read-only history.

## Key rotation

**Not covered.** Nothing in our sources describes a rotation procedure, so this repo does not claim one. Practical notes that follow from how age works, not from our setup: ciphertext is bound to the recipient keys it was made with, so after generating a new keypair, senders need the new public key and anything still queued under the old key needs re-encrypting or resubmitting.

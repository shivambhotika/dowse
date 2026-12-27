# Helping with Dowse

## Report a problem

Open an [issue](https://github.com/shivambhotika/dowse/issues). Say what you did, what happened, what you expected, and your Dowse and system versions. **Do not attach private files or pictures that show them.** For a security problem, read [SECURITY.md](SECURITY.md) first.

## Send a change

1. For anything large, open an issue first so we can agree on it.
2. Read [AGENTS.md](AGENTS.md). Section 2 lists the rules that must not be broken.
3. Build and test with the commands in the [README](README.md).
4. Add a test for each fix. Never weaken or skip a test to make it pass.
5. Send a pull request that says what changed, how you checked it, and what you did not check.

Some rules that matter most:

- Use made-up files and names in tests, never real ones.
- Test with a temporary folder and a port other than `7842`, so your own Dowse is not touched.
- All network use goes through `NetworkGate`, and all file changes through `ActionLedger`.
- Words in the app should be short and plain.

By sending a change you agree that it is shared under the [MIT License](LICENSE).

Please be kind and respectful to everyone here.

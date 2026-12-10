# Repository Instructions

## GitHub Delivery

- The user has authorized GitHub delivery by default for every completed update
  in this repository. Do not ask for upload confirmation again unless the user
  changes this preference or an action falls outside the current task.
- After completing and verifying an update, commit its changes and push the
  current branch to `origin`. Preserve unrelated local changes. Never force-push
  or merge branches merely to upload an update.
- When software is packaged, upload the distributable to a GitHub Release as
  well. Use a DMG or ZIP for macOS applications, and keep generated binaries out
  of Git source history.
- Associate each release with the exact source commit used by its package.
  Use a distinct prerelease for a review build that retains an existing version;
  do not replace assets belonging to an already published version.
- Verify uploaded assets and provide their SHA256 checksums. Report the pushed
  commit or branch and the release link in the final response.
- If authentication, networking, verification, or publishing fails, state which
  step remains incomplete. Do not describe local files as uploaded.
- An explicit request to keep work local or skip publishing overrides this
  default.

# Roadmap

Ideas for later versions, in no particular order. None of them has a date.

- [ ] **16-word seeds (polyseed).** Create and import them as well as 25-word seeds, perhaps as the default for new wallets. The words include the wallet's approximate creation date, so an import would not need to ask for it.
- [ ] **Several wallets.** Keep more than one wallet on the phone and choose between them.
- [ ] **A package to download.** Install Inkan without building it from source. A [workflow for GitHub](.github/workflows/release.yml) is there, but it has not made a package yet. It builds the app twice from nothing and compares the two. A separate job signs the app and makes the package, and GitHub records where the package comes from. Before anybody should install one:
  - The workflow has to run, and the hashes of its libraries have to be in the repository.
  - Such a package has to be tried on a phone. It is signed with another version of `ldid` than the app so far.
  - `README.md` has to say how to check a package.

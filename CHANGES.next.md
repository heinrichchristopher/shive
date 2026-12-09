<!-- Changelog of the next release, as Unraid users read it under Plugins: one "- ..." item per user-visible change, English, lines up to 100 characters. -->
<!-- The Release workflow puts these lines as ###<version> into shive.plg, uses them as the release notes and empties this file (these comment lines stay). -->
- Fix: while a job ran, another plugin's dashboard tile could empty Shive's progress bars (and
  Shive could empty its bars), so the tile jumped every few seconds. Shive's bars are now its own.
- Dashboard tile: long names and progress lines wrap instead of widening the whole dashboard
  column; the rows look like those of Unraid's own tiles.
- Schedules, History and RDX tabs: long names, badges and dataset tags no longer stick out of
  their cards.

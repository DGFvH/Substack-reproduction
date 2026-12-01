# substack/data/operator_drop/: upload the 2026 results files here

Drop the official 2026 results files you downloaded in your browser here, through GitHub's **Add file**, then
**Upload files**. `substack/DOWNLOAD_GUIDE.md` says what to download and where.

- Start each file name with the state code: `TX_...`, `PA_...`, and so on.
- Keep each file under 5 MB and leave its contents unedited.
- These are official public-record results files, so they may be committed here.

On the next "run the analysis", the dispatcher copies each file into `substack/data/uploads/<id>/`, the folder
the analysis code reads. The analysis agent writes a converter for each layout.

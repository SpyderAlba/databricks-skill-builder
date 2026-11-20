# Contributing

This repository holds standalone tools, grouped into category folders (for example
`observability-tools/`). Videos link to the tool they use; there is no separate folder of
video material.

## Adding a tool

1. Pick its category folder. Create a new category only when no existing one fits, and give it
   its own `README.md` listing its tools.
2. Copy `_template/` into the category as a new folder named for the tool, in lowercase with
   hyphens (for example `observability-tools/limit-headroom-scanner`). Never put a date in the name.
3. Keep everything the tool needs inside its folder.
4. Fill in its `README.md` from the template, including the **Covers** line.
5. **List it in both READMEs**, so people can find it by searching:
   - the category's `README.md`: one row with a short description;
   - the main `README.md`: one row with the description **and** the Covers terms (the Databricks
     features, objects, APIs and clouds it deals with, written the way people search for them).
6. When a video covers the tool, add its link in the Video column of both tables and in the
   tool's README.
7. Open a pull request.

## What can go in

Everything here is public. Only add material that is safe to publish: no workspace URLs or
IDs, credentials, customer names, or internal-only information. Make workspace-specific
values (catalog, schema, warehouse) bundle variables, not hard-coded settings.

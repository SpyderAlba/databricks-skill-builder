# Databricks Skill Builder

Free, ready-to-use tools from the [Databricks Skill Builder](https://www.youtube.com/@databricksskillbuilder)
YouTube channel. Each tool installs in your own Databricks workspace, and you keep using it.

Every tool is listed below with what it does and the terms it covers, so you can search this page
(Ctrl+F / ⌘F) or GitHub for what you need.

## Observability tools

Tools that watch your Databricks account and workspaces and show what needs attention.
[All observability tools →](observability-tools/)

| Tool | What it does | Covers | Video |
|---|---|---|---|
| [Limit Headroom Scanner](observability-tools/limit-headroom-scanner/) | Tracks how close your account is to documented Databricks limits and quotas, so you can request an increase before a limit blocks work. A scheduled job scans your workspace and an AI/BI dashboard shows headroom, trends and limit changes. | Unity Catalog limits (catalogs per metastore, schemas per catalog, tables per schema and metastore, columns per table, volumes, functions, connections, storage credentials, external locations, tags and tag assignments, privileges / grants per object, ABAC policies per metastore, catalog, schema and table, principals per policy), Delta Sharing (shares, recipients, providers, tables per share), registered models and model versions, model serving and AI Search endpoints, clean rooms, Databricks Apps, jobs, pipelines, SQL warehouses, secret scopes, IP access lists · quotas, headroom, soft vs hard (adjustable) limits, limit increase requests · system tables, `information_schema`, REST APIs · AWS, Azure, GCP · Declarative Automation Bundle, scheduled job, AI/BI dashboard | Coming soon |

## Using a tool

Open its folder and follow its README. Most tools are
[Declarative Automation Bundles](https://docs.databricks.com/aws/en/dev-tools/bundles/) that you
deploy with the Databricks CLI.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)

# Changelog

## [1.1.3](https://github.com/MapColonies/helm-charts-new/compare/postgres-exporter-v1.1.2...postgres-exporter-v1.1.3) (2026-12-31)


### 🐛 Bug Fixes

* **postgres-exporter:** keep a valid severity when the connections query fails (MAPCO-10866) ([#318](https://github.com/MapColonies/helm-charts-new/issues/318)) ([8f9aa90](https://github.com/MapColonies/helm-charts-new/commit/8f9aa90d040e70d4cb7faf8edb541a0801727a24))

## [1.1.2](https://github.com/MapColonies/helm-charts-new/compare/postgres-exporter-v1.1.1...postgres-exporter-v1.1.2) (2026-12-28)


### 🐛 Bug Fixes

* **postgres-exporter, minio-monitoring:** render deleteRules for the alert UIDs when alerts are off ([#304](https://github.com/MapColonies/helm-charts-new/issues/304)) ([c3dad97](https://github.com/MapColonies/helm-charts-new/commit/c3dad9713ed5012fa5d7e638e3fc04bd56594c12))

## [1.1.1](https://github.com/MapColonies/helm-charts-new/compare/postgres-exporter-v1.1.0...postgres-exporter-v1.1.1) (2026-12-28)


### 🐛 Bug Fixes

* **postgres-exporter:** select job="postgres-exporter" in the QPS and cache hit alerts ([#299](https://github.com/MapColonies/helm-charts-new/issues/299)) ([68c0721](https://github.com/MapColonies/helm-charts-new/commit/68c07212d175e5b7de5005872b340c552ed366da))

## [1.1.0](https://github.com/MapColonies/helm-charts-new/compare/postgres-exporter-v1.0.0...postgres-exporter-v1.1.0) (2026-12-27)


### 🎉 Features

* **postgres-exporter:** add Grafana copies of the Prometheus PostgreSQL alerts (MAPCO-10866) ([#296](https://github.com/MapColonies/helm-charts-new/issues/296)) ([1c269dc](https://github.com/MapColonies/helm-charts-new/commit/1c269dcf71d42affaa07a1d13f139bb08a42cbd4))

## 1.0.0 (2026-12-27)


### 🎉 Features

* **postgres-exporter:** wrap the upstream chart with MapColonies defaults (MAPCO-10866) ([#293](https://github.com/MapColonies/helm-charts-new/issues/293)) ([8f31bd4](https://github.com/MapColonies/helm-charts-new/commit/8f31bd4a3e56d99000d7a802c777222e0bf79f4d))

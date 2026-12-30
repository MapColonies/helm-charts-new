# Changelog

## [2.4.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v2.3.1...grafana-v2.4.0) (2026-12-30)


### 🎉 Features

* **grafana:** let a silent="true" label mute an alert rule ([#288](https://github.com/MapColonies/helm-charts-new/issues/288)) ([c8eca3c](https://github.com/MapColonies/helm-charts-new/commit/c8eca3c53d461710624d9ff86b5def3210d94870))


### 🐛 Bug Fixes

* **grafana:** put the summary first in Slack messages and drop the raw query values (MAPCO-10866) ([#319](https://github.com/MapColonies/helm-charts-new/issues/319)) ([5721b00](https://github.com/MapColonies/helm-charts-new/commit/5721b0045e6c44276bc455c0b0afc7b7c5e7721a))

## [2.3.1](https://github.com/MapColonies/helm-charts-new/compare/grafana-v2.3.0...grafana-v2.3.1) (2026-12-22)


### 🐛 Bug Fixes

* **grafana:** write the dashboard files before Grafana starts ([#283](https://github.com/MapColonies/helm-charts-new/issues/283)) ([15dae7c](https://github.com/MapColonies/helm-charts-new/commit/15dae7cc963fdfb066b5fa8226f08a209fded8ac))

## [2.3.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v2.2.0...grafana-v2.3.0) (2026-12-21)


### 🎉 Features

* **grafana:** leave the external alerting fields out of Slack and Teams messages ([#274](https://github.com/MapColonies/helm-charts-new/issues/274)) ([4df1ea4](https://github.com/MapColonies/helm-charts-new/commit/4df1ea406199367b5804fdf619a811f426e7a7e9))

## [2.2.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v2.1.0...grafana-v2.2.0) (2026-12-02)


### 🎉 Features

* **grafana:** run 2 replicas with a clustered Alertmanager (MAPCO-10863) ([#264](https://github.com/MapColonies/helm-charts-new/issues/264)) ([db0436a](https://github.com/MapColonies/helm-charts-new/commit/db0436ad77c8b5c0cca317930e691512f5f44a7c))

## [2.1.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v2.0.1...grafana-v2.1.0) (2026-11-30)


### 🎉 Features

* **grafana:** guard the alerting provisioning folder against other teams' files (MAPCO-10863) ([#254](https://github.com/MapColonies/helm-charts-new/issues/254)) ([2ea9465](https://github.com/MapColonies/helm-charts-new/commit/2ea94655edeeb9e44ad0fd8e3aabc2e953963a7e))

## [2.0.1](https://github.com/MapColonies/helm-charts-new/compare/grafana-v2.0.0...grafana-v2.0.1) (2026-11-29)


### 🐛 Bug Fixes

* **grafana:** give each sidecar its own health port and use k8s-sidecar 2.14.3 (MAPCO-10863) ([#229](https://github.com/MapColonies/helm-charts-new/issues/229)) ([5a74a13](https://github.com/MapColonies/helm-charts-new/commit/5a74a133c259cf5df5984f1dc530a24a5fbc1e7b))

## [2.0.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v1.4.0...grafana-v2.0.0) (2026-11-11)


### ⚠ BREAKING CHANGES

* **grafana:** upgrade to Grafana 13.2.5 with MapLibre (MAPCO-12583) ([#199](https://github.com/MapColonies/helm-charts-new/issues/199))

### 🎉 Features

* **grafana:** upgrade to Grafana 13.2.5 with MapLibre (MAPCO-12583) ([#199](https://github.com/MapColonies/helm-charts-new/issues/199)) ([e73f103](https://github.com/MapColonies/helm-charts-new/commit/e73f1031c08ab3d1fc0ddb037274dd789b67354d))


### 🔧 Miscellaneous Chores

* **master:** release grafana 1.4.0 ([#193](https://github.com/MapColonies/helm-charts-new/issues/193)) ([8553516](https://github.com/MapColonies/helm-charts-new/commit/8553516e10039b3461ce8e643de7473721cf39c2))

## [1.4.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v1.3.0...grafana-v1.4.0) (2026-10-29)


### 🎉 Features

* **grafana,gatekeeper-constraints:** one Slack digest per team for deploy alerts ([#190](https://github.com/MapColonies/helm-charts-new/issues/190)) ([661d2eb](https://github.com/MapColonies/helm-charts-new/commit/661d2eb566506f15ba1ba3e0fb31b45be5308c4d))


### 🔧 Miscellaneous Chores

* **master:** release grafana 1.4.0 ([#191](https://github.com/MapColonies/helm-charts-new/issues/191)) ([5392881](https://github.com/MapColonies/helm-charts-new/commit/5392881caa58bf1ac19dd118e73f8aae9386a73f))

## [1.3.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v1.2.0...grafana-v1.3.0) (2026-10-25)


### 🎉 Features

* **grafana,gatekeeper-constraints:** readable message for no-resolve notifications ([#175](https://github.com/MapColonies/helm-charts-new/issues/175)) ([7695d71](https://github.com/MapColonies/helm-charts-new/commit/7695d712765cc5bfe4e8253c6142f655ef9da43c))

## [1.2.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v1.1.0...grafana-v1.2.0) (2026-10-21)


### 🎉 Features

* add criticality filed to values based releases ([#112](https://github.com/MapColonies/helm-charts-new/issues/112)) ([d100d1e](https://github.com/MapColonies/helm-charts-new/commit/d100d1e1cd98bf70ccf171c074f1a273b0de1412))
* **alloy,grafana,gatekeeper-constraints:** deploy-time alerts for gatekeeper workload policy warnings ([#163](https://github.com/MapColonies/helm-charts-new/issues/163)) ([74247ba](https://github.com/MapColonies/helm-charts-new/commit/74247bac14c9066cbf913a51acf6d66d8c4d4ee7))

## [1.1.0](https://github.com/MapColonies/helm-charts-new/compare/grafana-v1.0.2...grafana-v1.1.0) (2026-07-19)


### 🎉 Features

* **grafana:** enabled the sidecar dashboard to load dashboards ([#89](https://github.com/MapColonies/helm-charts-new/issues/89)) ([c396046](https://github.com/MapColonies/helm-charts-new/commit/c396046fc970454ca54ebf8019861aa628c791d5))
* **grafana:** support alerts and datasources sidecar ([#99](https://github.com/MapColonies/helm-charts-new/issues/99)) ([d76d0fd](https://github.com/MapColonies/helm-charts-new/commit/d76d0fd799ddf617a2c2c7a216ae7eaf704087be))

## [1.0.2](https://github.com/MapColonies/helm-charts-new/compare/grafana-v1.0.1...grafana-v1.0.2) (2026-05-20)


### 🔗 Dependencies

* **grafana:** update image version to 1.1.1 ([#84](https://github.com/MapColonies/helm-charts-new/issues/84)) ([febce2a](https://github.com/MapColonies/helm-charts-new/commit/febce2a15b515e4f21725835cc84e6a4c9b4cc5c))

## [1.0.1](https://github.com/MapColonies/helm-charts-new/compare/grafana-v1.0.0...grafana-v1.0.1) (2026-05-20)


### 🔗 Dependencies

* **grafana:** update image version to 1.0.0 ([#81](https://github.com/MapColonies/helm-charts-new/issues/81)) ([b5e8e9e](https://github.com/MapColonies/helm-charts-new/commit/b5e8e9edb766cc88282e03b542fde027e4bb0e24))
* **grafana:** update image version to 1.1.0 ([#83](https://github.com/MapColonies/helm-charts-new/issues/83)) ([ca4bf40](https://github.com/MapColonies/helm-charts-new/commit/ca4bf404bfbc169ec8bb4ec927886da2ef3e2513))

## 1.0.0 (2026-03-23)


### 🎉 Features

* **grafana:** add initial Chart.yaml and values.yaml for Grafana deployment ([#35](https://github.com/MapColonies/helm-charts-test/issues/35)) ([13686ad](https://github.com/MapColonies/helm-charts-test/commit/13686ade8ff85f8f4172cb4cb5c095144e222920))

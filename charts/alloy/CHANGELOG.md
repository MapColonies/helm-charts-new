# Changelog

## [1.7.0](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.6.0...alloy-v1.7.0) (2026-12-29)


### 🎉 Features

* **alloy:** add Grafana copies of the Prometheus alloy-pipeline rules (MAPCO-10866) ([#308](https://github.com/MapColonies/helm-charts-new/issues/308)) ([aa1ce71](https://github.com/MapColonies/helm-charts-new/commit/aa1ce719365a10432cfe936aec89b4e8c324e052))

## [1.6.0](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.5.1...alloy-v1.6.0) (2026-12-21)


### 🎉 Features

* **alloy:** add the external alerting fields to the alert rules ([#271](https://github.com/MapColonies/helm-charts-new/issues/271)) ([8447665](https://github.com/MapColonies/helm-charts-new/commit/84476652f24f5354657dad224006556cb1534f31))

## [1.5.1](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.5.0...alloy-v1.5.1) (2026-12-13)


### 🐛 Bug Fixes

* **alloy:** alert only on the release namespace's Alloy (MAPCO-10863) ([#268](https://github.com/MapColonies/helm-charts-new/issues/268)) ([111a296](https://github.com/MapColonies/helm-charts-new/commit/111a2968c43cf233497c1398200fb5595828d12e))

## [1.5.0](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.4.0...alloy-v1.5.0) (2026-11-25)


### 🎉 Features

* **alloy:** add support for log sampling (MAPCO-10920) ([#183](https://github.com/MapColonies/helm-charts-new/issues/183)) ([88cbda9](https://github.com/MapColonies/helm-charts-new/commit/88cbda97ffc19259269d1f4286a9c7bab05ee50d))
* **alloy:** collect pod logs in a StatefulSet and stop re-sending old logs (MAPCO-11983) ([#186](https://github.com/MapColonies/helm-charts-new/issues/186)) ([ec12418](https://github.com/MapColonies/helm-charts-new/commit/ec1241882cb1eff74847697e3506313d97bf0254))
* **alloy:** put the dashboards in the alert rules folder and pin their datasources (MAPCO-12776) ([#227](https://github.com/MapColonies/helm-charts-new/issues/227)) ([79fbf39](https://github.com/MapColonies/helm-charts-new/commit/79fbf39a25531146820633ae19c1ac3b95c1e31e))

## [1.4.0](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.3.0...alloy-v1.4.0) (2026-11-24)


### 🎉 Features

* **alloy,blackbox-lib:** nested alert folders &lt;team&gt;/&lt;component&gt; (MAPCO-10859) ([#215](https://github.com/MapColonies/helm-charts-new/issues/215)) ([7108c3c](https://github.com/MapColonies/helm-charts-new/commit/7108c3cc2bb1dd475c249559a6a64a47036ef2af))

## [1.3.0](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.2.0...alloy-v1.3.0) (2026-10-21)


### 🎉 Features

* add criticality filed to values based releases ([#112](https://github.com/MapColonies/helm-charts-new/issues/112)) ([d100d1e](https://github.com/MapColonies/helm-charts-new/commit/d100d1e1cd98bf70ccf171c074f1a273b0de1412))
* **alloy,grafana,gatekeeper-constraints:** deploy-time alerts for gatekeeper workload policy warnings ([#163](https://github.com/MapColonies/helm-charts-new/issues/163)) ([74247ba](https://github.com/MapColonies/helm-charts-new/commit/74247bac14c9066cbf913a51acf6d66d8c4d4ee7))

## [1.2.0](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.1.4...alloy-v1.2.0) (2026-07-16)


### 🎉 Features

* **alloy:** add alerts ([#100](https://github.com/MapColonies/helm-charts-new/issues/100)) ([48ed7ca](https://github.com/MapColonies/helm-charts-new/commit/48ed7caf30696dcc0fece9b858ca62a428f8863c))

## [1.1.4](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.1.3...alloy-v1.1.4) (2026-06-21)


### 🐛 Bug Fixes

* **alloy:** update versions and seperate config to blocks ([#93](https://github.com/MapColonies/helm-charts-new/issues/93)) ([1f756a1](https://github.com/MapColonies/helm-charts-new/commit/1f756a1ef6fa16c6ac015e9e7b7c8e5c34d63522))

## [1.1.3](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.1.2...alloy-v1.1.3) (2026-06-14)


### 🐛 Bug Fixes

* **alloy:** add conditional checks for JSON parsing in transform processor ([#88](https://github.com/MapColonies/helm-charts-new/issues/88)) ([3831b03](https://github.com/MapColonies/helm-charts-new/commit/3831b036bd3f0f0e33145913ccfffc9aad22ab98))

## [1.1.2](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.1.1...alloy-v1.1.2) (2026-06-04)


### 🐛 Bug Fixes

* **alloy:** scope k8sattributes enrichment per namespace MAPCO-10609 ([#86](https://github.com/MapColonies/helm-charts-new/issues/86)) ([50214cb](https://github.com/MapColonies/helm-charts-new/commit/50214cba77e49d8eda2d9ee9a977bd180bec187d))

## [1.1.1](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.1.0...alloy-v1.1.1) (2026-04-16)


### 🐛 Bug Fixes

* **alloy:** add pod annotations for Prometheus scraping ([#75](https://github.com/MapColonies/helm-charts-new/issues/75)) ([bda197f](https://github.com/MapColonies/helm-charts-new/commit/bda197f284caf8f6c104d43de7fd5ef75a039eb3))

## [1.1.0](https://github.com/MapColonies/helm-charts-new/compare/alloy-v1.0.0...alloy-v1.1.0) (2026-04-15)


### 🎉 Features

* Add deployment and statefulset labels to alloy ([#70](https://github.com/MapColonies/helm-charts-new/issues/70)) ([024769c](https://github.com/MapColonies/helm-charts-new/commit/024769c5aced6007824e8974f8f6ef8744a7e5f0))
* **alloy:** upgrade Grafana Alloy to v1.15.0 and Helm chart to 1.7.0 MAPCO-10178 ([#72](https://github.com/MapColonies/helm-charts-new/issues/72)) ([5b09d19](https://github.com/MapColonies/helm-charts-new/commit/5b09d190d8e69f3240104c73b29ce068d48bce2d))

## 1.0.0 (2026-03-24)


### 🎉 Features

* add alloy ([#43](https://github.com/MapColonies/helm-charts-test/issues/43)) ([80f1369](https://github.com/MapColonies/helm-charts-test/commit/80f13699b433b9527f821600798091d49101a99a))

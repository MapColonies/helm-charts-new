# Changelog

## [1.4.0](https://github.com/MapColonies/helm-charts-new/compare/sftpgo-stack-v1.3.1...sftpgo-stack-v1.4.0) (2026-12-31)


### 🎉 Features

* **sftpgo-stack:** add Grafana copies of the Prometheus SFTP storage rules (MAPCO-10866) ([#314](https://github.com/MapColonies/helm-charts-new/issues/314)) ([b8a6bfa](https://github.com/MapColonies/helm-charts-new/commit/b8a6bfa3daba3e8095d07325854d989e963e5891))

## [1.3.1](https://github.com/MapColonies/helm-charts-new/compare/sftpgo-stack-v1.3.0...sftpgo-stack-v1.3.1) (2026-11-25)


### ♻️ Code Refactoring

* **jenkins,sftpgo-stack:** rename dashboards.datasourceUid to dashboards.prometheusDatasourceUid ([#231](https://github.com/MapColonies/helm-charts-new/issues/231)) ([723955b](https://github.com/MapColonies/helm-charts-new/commit/723955bbc785c5fc6a03aba1d378e200c08048f1))

## [1.3.0](https://github.com/MapColonies/helm-charts-new/compare/sftpgo-stack-v1.2.2...sftpgo-stack-v1.3.0) (2026-11-24)


### 🎉 Features

* add criticality filed to values based releases ([#112](https://github.com/MapColonies/helm-charts-new/issues/112)) ([d100d1e](https://github.com/MapColonies/helm-charts-new/commit/d100d1e1cd98bf70ccf171c074f1a273b0de1412))
* **sftpgo-stack:** provision grafana dashboards (MAPCO-12789) ([#212](https://github.com/MapColonies/helm-charts-new/issues/212)) ([172cd1b](https://github.com/MapColonies/helm-charts-new/commit/172cd1bbab92ccb62588347bed7a24483b86891f))


### 🐛 Bug Fixes

* **sftp:** remove node-exporter service ([#73](https://github.com/MapColonies/helm-charts-new/issues/73)) ([eadeae5](https://github.com/MapColonies/helm-charts-new/commit/eadeae5313b7f18ff9c3c2c61d20eab6571d7377))

## [1.2.2](https://github.com/MapColonies/helm-charts-test/compare/sftpgo-stack-v1.2.1...sftpgo-stack-v1.2.2) (2026-03-30)


### 🔧 Miscellaneous Chores

* **sftpgo:** update sftpgo dependency to 0.44.0 ([#63](https://github.com/MapColonies/helm-charts-test/issues/63)) ([d411ed8](https://github.com/MapColonies/helm-charts-test/commit/d411ed82835b1f9d2c71f69a9de0d1e5ae0124d7))

## [1.2.1](https://github.com/MapColonies/helm-charts-test/compare/sftpgo-stack-v1.2.0...sftpgo-stack-v1.2.1) (2026-03-24)


### ♻️ Code Refactoring

* **sftpgo:** migrate to openshift-routes ([#34](https://github.com/MapColonies/helm-charts-test/issues/34)) ([906f7f2](https://github.com/MapColonies/helm-charts-test/commit/906f7f2e3bdfd0cee52c949bcf802ad2e31ac22e))

## [1.2.0](https://github.com/MapColonies/helm-charts-test/compare/sftpgo-stack-v1.1.0...sftpgo-stack-v1.2.0) (2026-03-16)


### 🎉 Features

* **sftpgo:** add service name support to route ([#31](https://github.com/MapColonies/helm-charts-test/issues/31)) ([bc2f11f](https://github.com/MapColonies/helm-charts-test/commit/bc2f11f9c45516962031b7e0ce3b9fcb0a2718eb))


### 🔧 Miscellaneous Chores

* app version of sftpgo node-exporter ([7c28270](https://github.com/MapColonies/helm-charts-test/commit/7c28270a32eebdc40882844f107448437350ec65))

## [1.1.0](https://github.com/MapColonies/helm-charts-test/compare/sftpgo-stack-v1.0.0...sftpgo-stack-v1.1.0) (2026-01-26)


### 🎉 Features

* **global:** enhance sub-chart dependency build process and update service configuration ([#23](https://github.com/MapColonies/helm-charts-test/issues/23)) ([99f8f4f](https://github.com/MapColonies/helm-charts-test/commit/99f8f4f1a58ea41f6fa20288e953c18baa032218))

## 1.0.0 (2026-01-19)


### 🎉 Features

* update sftpgo route annotations and service configuration ([#21](https://github.com/MapColonies/helm-charts-test/issues/21)) ([d154842](https://github.com/MapColonies/helm-charts-test/commit/d154842840d732bcc96179d53d679e81266cca92))


### ♻️ Code Refactoring

* **charts:** move charts under charts/ and update dependencies  MAPCO-9044 ([#15](https://github.com/MapColonies/helm-charts-test/issues/15)) ([504bae5](https://github.com/MapColonies/helm-charts-test/commit/504bae587e43daf53305462733d27761df123ca4))

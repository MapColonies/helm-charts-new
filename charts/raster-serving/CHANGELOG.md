# Changelog

## [2.0.0](https://github.com/MapColonies/helm-charts-new/compare/raster-serving-v1.1.1...raster-serving-v2.0.0) (2026-12-01)


### ⚠ BREAKING CHANGES

* **raster-serving:** pycsw charts are pulled from helm/common instead of helm/raster, pycsw CORS is disabled (Access-Control-Allow-Headers now comes from nginx as "*"), and the public pycsw server URL is derived from the nginx route instead of http://localhost:8000.

### 🎉 Features

* **raster-serving:** upgrade pycsw and pycsw-private to common chart 7.0.5 ([#244](https://github.com/MapColonies/helm-charts-new/issues/244)) ([4bfccbf](https://github.com/MapColonies/helm-charts-new/commit/4bfccbf7be428a655ca95fc92e558369660d05fc))

## [1.1.1](https://github.com/MapColonies/helm-charts-new/compare/raster-serving-v1.1.0...raster-serving-v1.1.1) (2026-09-24)


### 🐛 Bug Fixes

* **raster-core,raster-serving,raster-export,raster-ingestion:** update raster values (MAPCO-11635) ([#146](https://github.com/MapColonies/helm-charts-new/issues/146)) ([c3a75ba](https://github.com/MapColonies/helm-charts-new/commit/c3a75ba892fc23895c9fa960ce26b58ddad18427))

## [1.1.0](https://github.com/MapColonies/helm-charts-new/compare/raster-serving-v1.0.0...raster-serving-v1.1.0) (2026-09-02)


### 🎉 Features

* **raster-core,raster-serving,raster-export,raster-ingestion:** upgrade raster charts versions ([#131](https://github.com/MapColonies/helm-charts-new/issues/131)) ([4f52001](https://github.com/MapColonies/helm-charts-new/commit/4f52001eed57c57bfc6614e1f00270e7227ff615))


### Helm Chart Updates

* added raster helm charts ([#105](https://github.com/MapColonies/helm-charts-new/issues/105)) ([4df66fc](https://github.com/MapColonies/helm-charts-new/commit/4df66fc940c7fc41741d0ac022c57cea20ce3f54))
* **raster-core:** change raster charts names and removed app versions ([#141](https://github.com/MapColonies/helm-charts-new/issues/141)) ([c0c6b53](https://github.com/MapColonies/helm-charts-new/commit/c0c6b5315eb6fd9a74c340be0427003e6918e954))

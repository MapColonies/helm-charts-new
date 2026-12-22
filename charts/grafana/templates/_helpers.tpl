{{/*
Env var (and Secret key) holding a team's webhook URL: <TEAM>_WEBHOOK, team upper-cased with
"-" as "_". A team starting with a digit gets a TEAM_ prefix (3d -> TEAM_3D_WEBHOOK), because
envFrom skips names that are not valid env var names, which cannot start with a digit.
  {{ include "grafana.webhookEnv" .team }}
*/}}
{{- define "grafana.webhookEnv" -}}
{{- if not (regexMatch "^[a-z0-9_-]+$" (toString .)) -}}
{{- fail (printf "grafana.alertingTeamsWebhooks: team %q must only contain a-z, 0-9, - and _" (toString .)) -}}
{{- end -}}
{{- $name := upper (toString .) | replace "-" "_" -}}
{{- if regexMatch "^[0-9]" $name -}}{{ $name = printf "TEAM_%s" $name }}{{- end -}}
{{- printf "%s_WEBHOOK" $name -}}
{{- end }}

{{/*
Name of the ConfigMap that holds the chart's own alerting provisioning files
(contact points, notification policy, notification templates).
*/}}
{{- define "grafana.alertingProvisioningName" -}}
{{- printf "%s-alerting-provisioning" .Release.Name -}}
{{- end }}

{{/*
Data keys of that ConfigMap. The alerting provisioning guard trusts exactly these files
(as named by the alerts sidecar with UNIQUE_FILENAMES), so keep this list in sync with
templates/alerting-provisioning.yaml.
*/}}
{{- define "grafana.alertingProvisioningKeys" -}}
contact-points.yaml notification-policy.yaml
{{- if .Values.grafana.alertingTeamsWebhooks }} notification-templates.yaml{{ end }}
{{- end }}

{{/*
Values for the dashboards LIST init container (grafana.extraInitContainers in values.yaml). The
upstream chart runs that list through toYaml, which wraps lines over 80 characters (breaking a
template action across a quoted string), then tpl with the upstream chart's context: so these take
that context (.Values is the grafana subchart's) and keep each value in values.yaml one short line.
*/}}
{{- define "grafana.dashboardsList.name" -}}
{{- if or (not .Values.sidecar.dashboards.enabled) .Values.sidecar.dashboards.initDashboards -}}
{{- fail "grafana.extraInitContainers: drop the init-sc-dashboard-list entry when the dashboards sidecar is off or initDashboards is on" -}}
{{- end -}}
{{- printf "%s-init-sc-dashboard-list" (include "grafana.name" .) -}}
{{- end }}

{{- define "grafana.dashboardsList.image" -}}
{{- $image := .Values.sidecar.image -}}
{{- printf "%s/%s:%s" (.Values.global.imageRegistry | default $image.registry) $image.repository $image.tag -}}
{{- with $image.sha }}@sha256:{{ . }}{{ end -}}
{{- end }}

{{- /* Empty means any value, as when the sidecar has no LABEL_VALUE. */}}
{{- define "grafana.dashboardsList.labelValue" -}}
{{- with .Values.sidecar.dashboards.labelValue }}{{ tpl . $ }}{{ end -}}
{{- end }}

{{- define "grafana.dashboardsList.folder" -}}
{{- .Values.sidecar.dashboards.folder }}{{ with .Values.sidecar.dashboards.defaultFolderName }}/{{ . }}{{ end -}}
{{- end }}

{{- /* Without searchNamespace the sidecar reads its own namespace, which is the release's. */}}
{{- define "grafana.dashboardsList.namespace" -}}
{{- tpl (.Values.sidecar.dashboards.searchNamespace | default (list .Release.Namespace) | join ",") . -}}
{{- end }}

{{- /* An empty name would match no annotation and put every file in the top folder. */}}
{{- define "grafana.dashboardsList.folderAnnotation" -}}
{{- .Values.sidecar.dashboards.folderAnnotation | default "k8s-sidecar-target-directory" -}}
{{- end }}

{{- define "grafana.dashboardsList.logLevel" -}}
{{- .Values.sidecar.dashboards.logLevel | default .Values.sidecar.logLevel | default "INFO" -}}
{{- end }}

{{- /* One field of grafana.sidecar.resources: (list <context> "limits" "cpu" <default>). */}}
{{- define "grafana.dashboardsList.resource" -}}
{{- $ctx := index . 0 -}}
{{- dig (index . 1) (index . 2) (index . 3) $ctx.Values.sidecar.resources -}}
{{- end }}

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

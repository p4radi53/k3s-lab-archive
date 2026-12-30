{{- define "tenant.name" -}}
{{- required "name is set by the tenants ApplicationSet" .Values.name -}}
{{- end -}}

{{- define "tenant.group" -}}
{{- .Values.org }}:{{ .Values.team | default (printf "k3s-lab-%s" (include "tenant.name" .)) -}}
{{- end -}}

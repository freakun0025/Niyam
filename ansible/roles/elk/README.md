# elk

Runs the logging stack inside the cluster, in namespace `logging` (ARCHITECTURE ADR-2):
Elasticsearch (StatefulSet with a PVC), Logstash, Kibana behind an Ingress at
`kibana.niyam.local`, and Filebeat as a DaemonSet. Filebeat tails the application
namespace only, Logstash parses the one-JSON-object-per-line format into `app.*`, and
the documents land in `niyam-app-YYYY.MM.dd` under the index template in
`infra/elasticsearch/index-template.json`.

The pipeline (`infra/logstash/pipeline/niyam.conf`) and the dashboard export
(`infra/kibana/dashboards.ndjson`) live outside the role so they can be edited and
reviewed on their own. The role re-imports the dashboards on every run, because saved
objects live on the Elasticsearch volume and do not survive `minikube delete`.

Security is deliberately off: a single-node cluster on a laptop, reachable only from
inside the cluster and through the Kibana ingress. See `WHAT_WILL_BREAK.md` B5, and
state it in the report.

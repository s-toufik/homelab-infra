# Kafka

Apache Kafka 4.x in KRaft mode: one node, broker and controller together, no ZooKeeper. Settings in [`values.yaml.gotmpl`](values.yaml.gotmpl).

| Listener | Address | Used by |
|---|---|---|
| PLAINTEXT | `kafka:9092` | pods in the homelab |
| EXTERNAL | `<domain>:9094` | the tailnet's devices (the Tailscale address only) |
| CONTROLLER | `localhost:9093` | the node itself (KRaft) |

Topics are created on first use (3 partitions), kept 7 days and at most 10 GiB per partition.

| Topic | Written by | Read by |
|---|---|---|
| `notifications` | tasker-service (notification cards, from its outbox) | notification-service (one consumer group for all replicas) |
| `<topic>.dlq` | the consumer of `<topic>` | you: events it could not read |

```bash
make topics                        # list
make topic-create TOPIC=demo       # create (PARTITIONS=3)
make consume TOPIC=demo            # read from the beginning
make groups                        # consumer groups and their lag
```

Browse it in [Kafka UI](../kafka-ui/README.md) at `https://<domain>:8080`.

## Metrics

Alloy collects Kafka's topic and consumer-group metrics (`job="kafka"`) and sends them to Prometheus:

| Metric | Meaning |
|--------|---------|
| `kafka_topic_partition_current_offset` | latest offset per partition (rate = messages in/s) |
| `kafka_consumergroup_lag` | lag per group / topic / partition |
| `kafka_consumergroup_current_offset` | committed offset per group |
| `kafka_brokers` | number of brokers seen |

If they stop after a Kafka upgrade with a protocol/version error, adjust `kafka_version` in [`observability/alloy/config.alloy`](../../observability/alloy/config.alloy).

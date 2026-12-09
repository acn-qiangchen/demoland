# private-alb-demo

A PoC of a **private origin** behind CloudFront: the ALB is **internal** (no public IP), ECS runs in
**private subnets with no internet route**, and the only way in is through **API Gateway's VPC link v2**.

```
viewer ──HTTPS──▶ CloudFront ──HTTPS + x-api-key──▶ API Gateway (REST, Regional, stage prod)
                                                       │  HTTP_PROXY, connection_type = VPC_LINK
                                                       │  VPC link v2 → integration_target = ALB ARN
                ┌──────────────────── VPC 10.0.0.0/16 (no IGW, no NAT) ───────────────────────┐
                │                                      ▼                                       │
                │   VPC link ENIs (vpclink-sg) ──:80──▶ internal ALB (alb-sg)                  │
                │                                      │ :80                                   │
                │                                      ▼                                       │
                │                         ECS Fargate kong/httpbin (ecs-sg, no public IP)      │
                │                                      │ :443                                  │
                │                                      ▼                                       │
                │           VPC endpoints: ecr.api · ecr.dkr · logs (interface) · s3 (gateway) │
                └──────────────────────────────────────────────────────────────────────────────┘
```

The app is the upstream [`kong/httpbin`](https://hub.docker.com/r/kong/httpbin) image. It's useful
here because `/headers`, `/ip` and `/anything` echo back exactly what reached the container, so you
can see the request after it passed through every hop.

## Why: public vs private ALB

| | `llm-longrun-demo` (public ALB) | `private-alb-demo` (this) |
| --- | --- | --- |
| ALB scheme | internet-facing, public IPs | **internal**, private IPs only |
| ALB SG ingress | `0.0.0.0/0 :80` | **only the VPC link SG** |
| API GW → ALB | `connection_type = INTERNET` | **`VPC_LINK`** (v2, direct to ALB) |
| ALB access control | secret `X-Origin-Verify` header rule | network: the ALB can't be reached from the internet |
| ECS tasks | public subnets + public IP | **private subnets, no public IP, no NAT** |
| Image pull / logs | over the internet | **VPC endpoints** |
| Direct API GW access | open | **blocked**: API key required, injected by CloudFront only |

REST APIs can use a **VPC link v2** (the `aws_apigatewayv2_vpc_link` resource) to integrate
**directly with an ALB**. VPC link v1 required an NLB in front of the ALB. In Terraform the integration is:

```hcl
connection_type    = "VPC_LINK"
connection_id      = aws_apigatewayv2_vpc_link.this.id
integration_target = aws_lb.this.arn
uri                = "http://${aws_lb.this.dns_name}/{proxy}"
```

## Security layers

1. **CloudFront → API GW**: every API method has `api_key_required = true`. CloudFront adds the
   key as an origin custom header (`x-api-key`), so a direct call to the public execute-api URL returns
   **403 Forbidden**. The integrations overwrite `x-api-key` with `redacted` before forwarding.
   Otherwise httpbin would echo the key back on `/headers`, and anyone could read it and bypass
   CloudFront. The deploy smoke test asserts this. To rotate the key, bump `keepers.rotation` on
   `random_password.api_key`. This is a PoC-grade lock: the key is a shared secret, held in Terraform
   state and the CloudFront config. For production, consider a Lambda authorizer or a WAF rule.
2. **API GW → ALB**: the ALB is internal, and its SG admits only the VPC link SG.
3. **ALB → ECS**: the task SG admits only the ALB SG on the app port.
4. **ECS egress**: there is no route to the internet at all. Tasks reach only the VPC endpoints.

## Endpoints worth trying

| Path | Shows |
| --- | --- |
| `/` | the httpbin Swagger UI |
| `/get` | request echo |
| `/headers` | headers as received by the container (`X-Amzn-Trace-Id`, `X-Forwarded-For`, …) |
| `/ip` | the client IP as seen by httpbin (via `X-Forwarded-For`) |
| `/anything` | echo for any method/body |
| `/status/503` | any status code (for testing error paths) |
| `/delay/5` | slow response (max 10s; CloudFront's origin read timeout is 30s and the API GW cap is 29s) |

## Infra inventory (`infra/private-alb-demo/terraform/`)

| File | Contents |
| --- | --- |
| `network.tf` | VPC, 2 private subnets (2 AZs), route table with no default route, 4 SGs chained SG-to-SG |
| `endpoints.tf` | Interface endpoints `ecr.api`, `ecr.dkr`, `logs` (private DNS) + S3 gateway endpoint |
| `alb.tf` | Internal ALB, ip target group (health `/status/200`), :80 listener → forward |
| `apigateway.tf` | VPC link v2, REST API (`/` + `/{proxy+}` ANY → VPC_LINK), stage `prod`, API key + usage plan |
| `cloudfront.tf` | One API GW origin with the `x-api-key` custom header; CachingDisabled |
| `ecs.tf` | Cluster, task def (x86_64, the ECR image), service in private subnets |
| `ecr.tf` / `iam.tf` / `logs.tf` | Mirror repo, execution role, log group |

There is no `Dockerfile` or `src/`: the deploy workflow pulls `kong/httpbin:<tag>` on the runner and
pushes it to this demo's ECR. The tasks can't reach Docker Hub, so this mirror step is required.
Upstream, kong/httpbin runs gunicorn on `:80` as root. We don't own that image, so the repo's
non-root rule for our own Dockerfiles doesn't apply here.

## Deploy / destroy

From the GitHub **Actions** tab:

- **private-alb-demo deploy**: inputs are `aws_role_arn`, `aws_region`, and `httpbin_tag` (default `0.2.3`).
  Steps: OIDC → state backend → ECR (targeted apply) → mirror image → full apply → rolling restart →
  **smoke test** (CloudFront `/get` must be 200; a direct execute-api `/get` should be 403).
- **private-alb-demo destroy**: `terraform destroy`.

No new OIDC deploy-role permissions are needed. Every service used (`apigateway`, `ec2` incl. VPC
endpoints, `elasticloadbalancing`, `ecs`, `ecr`, `logs`, `cloudfront`, `iam:CreateServiceLinkedRole`
for the VPC link's service-linked role) is already in `scripts/create-github-oidc-role.sh`.

## Manual checks after deploy

```bash
CF=<cloudfront_domain_name>
curl -s https://$CF/headers            # 200, shows the forwarded headers
curl -s -o /dev/null -w '%{http_code}\n' <api_gateway_invoke_url>/get   # 403 (no API key)
dig +short <alb_dns_name>              # 10.0.x.x private IPs only
```

## Cost notes

Approximate, us-east-1, while running:
- ALB: ~$0.0225/hr
- 3 interface endpoints × 2 AZs: ~$0.06/hr
- Fargate 0.25 vCPU / 0.5 GB: ~$0.012/hr

VPC link v2, API GW, and CloudFront are per-request. **Destroy when done.**

Deletion caveat: VPC link v2 ENIs are released asynchronously. If the first destroy fails on a subnet
or SG with a "has dependencies" error, wait a few minutes and re-run destroy.

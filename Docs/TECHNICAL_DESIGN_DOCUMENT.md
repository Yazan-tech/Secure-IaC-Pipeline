# Technical Design Document (TDD)
## Secure IaC Pipeline

| Field | Detail |
|---|---|
| **Document Version** | 1.0 |
| **Status** | Final |
| **Author** | Yazan Alsadeh |
| **Role** | DevSecOps Engineer |
| **Reviewer Role** | Senior Cloud Architect |
| **Primary Region** | `eu-central-1` (Frankfurt) |
| **DR Region** | `us-east-2` (Ohio) |
| **Last Updated** | 2026 |

---

## Table of Contents

1. [Document Purpose & Scope](#1-document-purpose--scope)
2. [System Overview](#2-system-overview)
3. [Architecture Decision Records (ADRs)](#3-architecture-decision-records-adrs)
4. [Security Deep Dive](#4-security-deep-dive)
5. [Networking & Connectivity](#5-networking--connectivity)
6. [CI/CD Strategy](#6-cicd-strategy)
7. [Disaster Recovery & Scalability](#7-disaster-recovery--scalability)
8. [Operational Excellence](#8-operational-excellence)
9. [Known Gaps & Remediation Roadmap](#9-known-gaps--remediation-roadmap)

---

## 1. Document Purpose & Scope

### 1.1 Purpose

This Technical Design Document describes the architecture, design decisions, security controls, and operational model of the **Secure IaC Pipeline** project. It is intended for engineers onboarding to the project, security reviewers performing architecture assessments, and platform teams evaluating the design for broader adoption.

The README serves as the operational reference (how to run things). This document serves as the architectural reference — the **why** behind every significant decision and the **how** of every control at the system level.

### 1.2 Scope

This document covers:

- Infrastructure provisioned by Terraform in both the `bootstrap` and `Infrastucture` workspaces
- The GitHub Actions CI/CD pipeline defined in `.github/workflows/deploy.yml`
- Ansible configuration management delivered over AWS Systems Manager
- Security controls at every layer: identity, network, data, and compute
- Networking topology and traffic flow within the AWS VPC
- Disaster recovery posture for Terraform state
- Monitoring and observability through CloudWatch

### 1.3 Architecture Snapshots

The following diagrams, produced by the project author, illustrate the system at two levels of abstraction.

**Simplified Architecture Overview** — shows the high-level relationship between GitHub Actions, the three delivery channels (Systems Manager, Ansible, and OIDC/Terraform), and the AWS resources they create and manage.

**Detailed Architecture** — shows the full AWS environment: the VPC with public and private subnets, EC2, RDS MySQL with Multi-AZ standby, CloudWatch monitoring, Secrets Manager, the S3 VPC Gateway Endpoint, and the Terraform state backend.

**CI/CD Pipeline Run** — a confirmed successful execution of all three pipeline stages (`checkov-scan` in 24s, `terraform-apply` in 38s, `ansible-deploy` in 1m 56s) against the live AWS environment.

---

## 2. System Overview

### 2.1 High-Level Description

The Secure IaC Pipeline automates the full lifecycle of AWS infrastructure — from state backend creation through compute and database provisioning to OS-level configuration — using a security-gated, fully keyless CI/CD pipeline.

The design is organised around three principles:

**Shift-left security.** Static analysis (Checkov) runs as the first pipeline stage, before any AWS API call is made. Terraform cannot apply unless the scan completes. This catches policy violations at the cheapest point in the lifecycle — pre-provisioning.

**Zero persistent secrets.** No IAM user credentials, no SSH private keys, and no database passwords are stored in GitHub Secrets, in code, or in environment variables. Authentication to AWS uses ephemeral OIDC tokens. Database credentials live exclusively in AWS Secrets Manager and are retrieved at apply time by the Terraform `data` source.

**Separation of concerns.** Terraform owns the *what* (which resources exist). Ansible owns the *how* (what is installed and configured on those resources). The CI/CD pipeline orchestrates the *when* — enforcing a strict ordering that prevents configuration management from running against infrastructure that does not yet exist or has not been security-validated.

### 2.2 Component Inventory

| Component | Technology | Purpose |
|---|---|---|
| IaC Provisioning | Terraform (AWS Provider 5.x) | Declare and provision all AWS resources |
| State Backend | S3 + DynamoDB | Remote, locked, versioned Terraform state |
| CI/CD Orchestration | GitHub Actions | Sequence and gate the three pipeline stages |
| Security Scan | Checkov (`bridgecrewio/checkov-action`) | Static analysis of Terraform before apply |
| Authentication | GitHub OIDC + IAM Role | Keyless, short-lived AWS credential exchange |
| Compute | EC2 (Ubuntu 24.04 LTS, `t2.micro`) | Application host |
| Database | RDS MySQL (`db.t3.micro`, Multi-AZ) | Managed relational database |
| Secrets | AWS Secrets Manager | Database credentials at rest |
| Configuration Mgmt | Ansible (local connection via SSM) | OS-level software installation |
| Remote Access | AWS Systems Manager (SSM) | Agentless-style command delivery, no SSH |
| Monitoring | CloudWatch + CloudWatch Agent | Logs, metrics, and flow analysis |
| Encryption | AWS KMS | CloudWatch Logs encryption |
| Network | VPC, Subnets, IGW, NAT GW, SG | Topology and traffic control |

---

## 3. Architecture Decision Records (ADRs)

An Architecture Decision Record documents a significant technical decision: the context in which it was made, the options considered, the choice made, and the consequences accepted.

---

### ADR-001: Terraform as the Infrastructure-as-Code Tool

**Status:** Accepted

**Context**

The project required a declarative, cloud-agnostic IaC tool capable of expressing complex AWS resource graphs, supporting remote state management, and integrating with static analysis tooling. The primary candidates were Terraform (HashiCorp), AWS CloudFormation, and AWS CDK.

**Decision**

Terraform with the AWS provider (`~> 5.0`) was selected.

**Reasoning**

CloudFormation is AWS-native and requires no additional toolchain, but it is tightly coupled to AWS, uses verbose JSON/YAML syntax, offers no built-in state locking independent of DynamoDB (which it requires you to set up outside its own model), and has a substantially smaller third-party ecosystem for static analysis. Policy-as-code tooling such as Checkov and TFLint have mature, continuously updated AWS Terraform rule sets but comparatively shallower CloudFormation coverage.

AWS CDK allows infrastructure to be expressed in general-purpose programming languages, which is powerful but introduces a build/synthesis step that adds complexity to CI pipelines and requires developers to have language-specific toolchains installed. CDK ultimately synthesises CloudFormation templates, inheriting CloudFormation's constraints around drift detection and stack update rollback behaviour.

Terraform provides a single, human-readable declarative language (HCL) that is platform-agnostic, has the richest ecosystem of security scanning rules in Checkov and TFLint, supports workspace-based isolation, and has an established pattern for bootstrap separation (managing the state backend as a separate, locally-initialised workspace before switching to remote state). The explicit resource dependency graph that Terraform constructs also makes it straightforward to reason about destruction order, which is important given RDS deletion protection.

**Consequences**

- Terraform state must be stored remotely with locking from the first non-bootstrap apply. The bootstrap workspace handles this by initialising locally and creating the S3/DynamoDB backend before any other workspace can run.
- Terraform provider binaries must not be committed to version control (see Known Gaps §9).
- Checkov rule sets must be kept current; pinning `bridgecrewio/checkov-action` to `master` introduces risk of upstream breaking changes.

---

### ADR-002: GitHub OIDC for AWS Authentication Instead of Static IAM Credentials

**Status:** Accepted

**Context**

GitHub Actions workflows that interact with AWS require authentication. The conventional approach is to create an IAM User, generate an access key pair, and store those keys as GitHub repository secrets (`AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`). Several risks accompany this pattern:

- IAM user credentials are long-lived; a compromised secret remains valid indefinitely or until manually rotated.
- Repository secrets are visible to any workflow running in the repository and can be exfiltrated by a malicious dependency in the build graph.
- IAM user credentials are not scoped to a specific repository, branch, or workflow; a leaked key can be used from anywhere.
- Credential rotation is a manual operational burden.

**Decision**

GitHub OIDC (OpenID Connect) token exchange with an AWS IAM Role was adopted. The workflow requests a short-lived OIDC token from GitHub's token endpoint (`token.actions.githubusercontent.com`) and exchanges it for temporary AWS STS credentials by assuming an IAM role.

**Reasoning**

The OIDC flow eliminates all of the static credential risks:

- No secrets are stored. The GitHub token is ephemeral (valid for the duration of one job) and the STS credentials derived from it are also time-limited (typically one hour).
- The IAM role's trust policy can be scoped to a specific GitHub organisation, repository, and branch using OIDC claim conditions (e.g., `repo:Yazan-tech/Secure-IaC-Pipeline:ref:refs/heads/main`). Credentials obtained by a workflow in a different repository or on a different branch cannot assume this role.
- There is no key rotation burden.
- AWS CloudTrail logs show the assumed role's ARN and the OIDC subject claim, giving clear attribution for every API call made by the pipeline.

**Implementation**

The workflow declares `id-token: write` and `contents: read` permissions. The `aws-actions/configure-aws-credentials@v4` action handles token request and role assumption. The role ARN `arn:aws:iam::583067667495:role/github-to-aws-ocid` is specified in `deploy.yml`.

**Consequences**

- The AWS account must have an IAM OIDC Identity Provider configured for `token.actions.githubusercontent.com`. This is a one-time manual setup step per account.
- The role ARN and AWS account ID are currently hardcoded in `deploy.yml`. Parameterising these via repository variables is the recommended next step (see §9).
- The `security-events: write` permission is declared in the workflow but is not currently exercised by the SARIF upload step, which uses `actions/upload-artifact` rather than `github/codeql-action/upload-sarif`. This is an over-grant that should be rectified.

---

### ADR-003: AWS Systems Manager (SSM) for Ansible Delivery Instead of SSH

**Status:** Accepted

**Context**

Ansible requires a transport mechanism to deliver and execute playbooks on managed nodes. The traditional mechanism is SSH. In a CI/CD context, SSH requires:

1. An SSH key pair to be generated, with the private key stored as a CI secret.
2. The EC2 instance to have port 22 open in its security group, at minimum to the GitHub Actions runner's IP range.
3. The runner's ephemeral IP to be dynamically fetched and added to the security group before each run, then removed afterwards — or a static IP range to be permanently whitelisted.
4. The known-hosts check to be disabled or the host key to be pre-populated, introducing a TOFU (Trust On First Use) risk.

The git history of this project shows that an SSH-based approach was tried and abandoned across roughly fifteen commits, during which the runner IP was dynamically fetched from `https://api.ipify.org`, inserted into a security group rule via Terraform, and the Ansible inventory was set to the EC2's public IP. This approach was fragile, introduced unnecessary network exposure, and complicated the Terraform state with ephemeral security group rules.

**Decision**

AWS Systems Manager Session Manager and `ssm:SendCommand` with `AWS-RunShellScript` are used to deliver and execute Ansible playbooks. Ansible runs on the EC2 instance itself using `connection: local`, so no network transport between the runner and the instance is involved at the Ansible protocol level.

**Reasoning**

SSM's architecture eliminates every SSH risk enumerated above:

- No SSH key pair is needed anywhere. No CI secret is required.
- Port 22 does not need to be open on the EC2 security group for any source. The EC2 instance communicates outbound over HTTPS (port 443) to the SSM regional endpoint. This is egress-only and does not expose the instance to inbound connections from the internet.
- The SSM agent runs as a daemon on the instance, authenticated to AWS via the instance's IAM role (`EC2AppRole`, which has `AmazonSSMManagedInstanceCore` attached). The CI runner authenticates to the `ssm:SendCommand` API using its OIDC-derived IAM credentials. The two sides of the channel are independently authenticated to AWS — there is no shared key.
- All SSM session activity is logged to CloudWatch Logs and optionally to S3, providing a full audit trail of every command executed on the instance, who initiated it, and when.
- The `send-command` API is a managed queue: if the instance is temporarily unavailable, the command remains queued rather than failing immediately. The pipeline polls command status with `aws ssm get-command-invocation` until success, failure, or timeout.

**Delivery Mechanism**

Playbooks are base64-encoded on the runner, written to the EC2 instance at `/opt/ansible/` via a `send-command`, and then executed sequentially in numbered order (00 through 04). Each execution is tracked as a separate SSM command invocation, and the pipeline polls for completion (up to 30 × 10-second intervals = 5 minutes per playbook) before proceeding to the next.

**Consequences**

- The EC2 instance must have the SSM Agent installed and running. This is bootstrapped via `user_data` using `snap install amazon-ssm-agent --classic`.
- The `user_data` script currently has a leading-space issue on the shebang line and uses `pip3 install` without `--break-system-packages`, both of which can cause the script to not execute fully on Ubuntu 24.04 (see §9).
- Each playbook has a 5-minute polling window. With five playbooks, the maximum Ansible phase duration is 25 minutes. Long-running package installs on slow mirrors may approach this limit.
- The instance must have outbound HTTPS access to reach the SSM endpoint. A VPC Interface Endpoint for SSM (`com.amazonaws.eu-central-1.ssm`) would remove the need for public internet access entirely and is the recommended hardening step.

---

### ADR-004: Two-Workspace Terraform Structure (Bootstrap + Infrastructure)

**Status:** Accepted

**Context**

Terraform requires a backend to store its state file. The most common remote backend for AWS is S3 with DynamoDB locking. However, the S3 bucket and DynamoDB table themselves must be created before the backend can be configured — a bootstrapping problem.

**Decision**

The project is split into two independent Terraform workspaces: `bootstrap` (initialised with a local backend to create the remote backend infrastructure) and `Infrastucture` (configured with the S3 remote backend created by bootstrap).

**Reasoning**

This is the canonical pattern for self-managed Terraform state. Alternative approaches include using Terraform Cloud/HCP Terraform as the backend (which eliminates the bootstrapping problem but introduces a third-party dependency and cost) or using a pre-created S3 bucket (which breaks the "everything is code" principle). The two-workspace separation gives complete auditability — the state backend itself is expressed as code and reproducible.

**Consequences**

- The bootstrap workspace must be applied manually once before the CI/CD pipeline can run.
- The bootstrap workspace currently references `provider = aws.us-east-2` for the S3 replica bucket but does not declare the corresponding provider alias. This must be resolved before the bootstrap can apply successfully (see §9, Gap #1).
- The Infrastructure workspace's `backend.tf` must be kept in sync with the actual bucket and table names created by bootstrap.

---

## 4. Security Deep Dive

### 4.1 Shift-Left Security with Checkov

**Principle.** Security defects are cheapest to fix before resources exist. The Checkov scan runs as Job 1 of the pipeline. Job 2 (`terraform-apply`) has `needs: checkov-scan`, which means it cannot start until Job 1 completes — regardless of outcome (because `soft_fail: true` is set on the Checkov action, allowing the pipeline to continue even with findings, while still generating the SARIF report).

In practice this means: every `git push` to `main` triggers a security scan of all Terraform code. Engineers see results within 24 seconds (the observed scan duration) before any AWS API call is made. Findings are exported as a SARIF file and uploaded as a workflow artifact for review.

**What Checkov scans.** Checkov evaluates the `./terraform` directory against its built-in AWS rule set. For this project, the rules most relevant to the provisioned resources include:

- EBS volume encryption (`CKV_AWS_8`)
- IMDSv2 enforcement (`CKV_AWS_79`)
- RDS storage encryption (`CKV_AWS_16`)
- RDS IAM authentication (`CKV_AWS_162`)
- RDS deletion protection (`CKV_AWS_293`)
- S3 bucket versioning, access logging, public access block
- Security group ingress rules (no unrestricted 0.0.0.0/0 on sensitive ports)
- KMS key rotation (`CKV_AWS_7`)

**Skip list governance.** Checks are skipped only when there is an accepted and documented reason. Each skip is registered in the `skip_check` list in `deploy.yml`. The project currently skips 15 checks. Skips should be reviewed on a cadence (recommended: quarterly) and re-evaluated as the infrastructure matures.

**Recommended improvement.** The `security-events: write` permission is declared but the SARIF output is uploaded via `actions/upload-artifact` rather than `github/codeql-action/upload-sarif`. Switching to `upload-sarif` would surface findings in the GitHub Security → Code Scanning tab, enabling triage, assignment, and dismissal workflows directly in GitHub.

### 4.2 Identity & Access Management

**OIDC Role (`github-to-aws-ocid`).** The GitHub Actions runner assumes this role for all AWS operations. The role's trust policy should include an `Condition` that restricts assumption to the specific repository and branch (`sub` claim: `repo:Yazan-tech/Secure-IaC-Pipeline:ref:refs/heads/main`). The role must have sufficient permissions to create, modify, and destroy all resources declared in Terraform.

**EC2 Instance Role (`EC2AppRole`).** The EC2 instance is granted a separate IAM role with three managed policies:

- `AmazonSSMManagedInstanceCore` — allows the SSM Agent to register with the SSM service and receive commands.
- `AmazonS3ReadOnlyAccess` — allows the instance to read from S3 (scoped by the role; further restriction to specific buckets is recommended).
- `CloudWatchAgentServerPolicy` — allows the CloudWatch Agent to publish metrics and logs.

This follows the principle of least privilege: the instance role is narrowly scoped to what the instance's software actually needs.

**RDS Enhanced Monitoring Role.** A separate IAM role with `AmazonRDSEnhancedMonitoringRole` is created for RDS Enhanced Monitoring. RDS Enhanced Monitoring runs an agent inside the DB instance and requires its own service-linked role to publish OS-level metrics to CloudWatch.

### 4.3 IMDSv2 Enforcement

The EC2 Instance Metadata Service (IMDS) provides instance-level information (including temporary IAM credentials for the instance role) to processes running on the instance. IMDSv1 is vulnerable to Server-Side Request Forgery (SSRF) attacks: a compromised application that can make HTTP requests can reach `http://169.254.169.254/` and retrieve the instance's IAM credentials without any additional authentication.

IMDSv2 eliminates this risk by requiring a session token that must be obtained via a PUT request before any metadata can be read. A GET-only SSRF attack cannot obtain the session token. The Terraform resource sets:

```hcl
metadata_options {
  http_endpoint               = "enabled"
  http_tokens                 = "required"   # Enforces IMDSv2
  http_put_response_hop_limit = 1            # Prevents container escape to IMDS
}
```

The `http_put_response_hop_limit = 1` setting ensures that the PUT request to obtain the session token cannot traverse a container network boundary, preventing a compromised container workload from reaching the host instance's IMDS.

### 4.4 KMS Encryption

**CloudWatch Logs.** A customer-managed KMS key (`aws_kms_key.cloudwatch_logs_key`) with automatic annual rotation enabled is used to encrypt the VPC Flow Logs CloudWatch Log Group. Using a customer-managed key (CMK) rather than the AWS-managed key gives control over key policy (who can use the key to decrypt), key rotation policy, and the ability to revoke access by disabling the key.

The KMS key policy grants:
- `kms:*` to the AWS account root (break-glass access).
- `kms:Encrypt`, `kms:Decrypt`, `kms:GenerateDataKey*`, `kms:DescribeKey`, and `kms:GetKeyRotationStatus` to the CloudWatch Logs service principal (`logs.amazonaws.com`) scoped to the account and region.

**RDS Storage.** `storage_encrypted = true` is set on the RDS instance, enabling AWS-managed encryption at rest using the default RDS KMS key. Encrypting at rest protects data on the underlying EBS volumes in the event of physical media theft or improper decommissioning.

**EBS Root Volume.** `encrypted = true` is set on the EC2 root block device, providing the same at-rest protection for the application server's filesystem.

**S3 State Bucket.** The primary Terraform state S3 bucket uses SSE-S3 (`AES256`) server-side encryption. The access-log bucket uses the same. Using SSE-S3 rather than SSE-KMS is an accepted trade-off for the state bucket: state files contain Terraform resource metadata (not application data), and SSE-S3 provides sufficient protection without the additional KMS API call overhead on every state read/write.

### 4.5 Secrets Management

**Pattern.** Database credentials are never stored in `.tfvars` files, environment variables, Terraform outputs, or the state file in plaintext. The pattern used is:

1. An operator manually creates the secret in AWS Secrets Manager before the first `terraform apply`:
   ```bash
   aws secretsmanager create-secret \
     --name "rds-db-secret" \
     --region eu-central-1 \
     --secret-string '{"username":"...","password":"..."}'
   ```
2. The Terraform `data "aws_secretsmanager_secret_version"` source reads the secret at apply time.
3. The secret values are passed directly to the `aws_db_instance` resource's `username` and `password` attributes.

**Why this matters.** Terraform stores a representation of the plan and applied state, which can include sensitive resource attributes. The `aws_db_instance` resource marks `password` as sensitive in the provider schema, which prevents it from appearing in plan output, but it is still stored in the state file (encrypted at rest in S3). The key benefit of Secrets Manager is that the credential source of truth is in a dedicated secrets store with fine-grained IAM access control and audit logging, rather than in a `.tfvars` file that might be committed, or a GitHub Secret that is accessible to all workflows in the repository.

### 4.6 Security Groups

Three security groups are defined in `security.tf`:

**EC2 Security Group (`ec2_sg`)**

| Direction | Port | Protocol | Source | Purpose |
|---|---|---|---|---|
| Ingress | 80 | TCP | `0.0.0.0/0` | HTTP (Nginx) |
| Ingress | 443 | TCP | `0.0.0.0/0` | HTTPS |
| Ingress | 22 | TCP | `176.29.163.89/32` | SSH (legacy; see §9 Gap #3) |
| Egress | All | All | `0.0.0.0/0` | Outbound (required for SSM, apt, etc.) |

> **Security Note.** The SSH ingress rule is a remnant from the pre-SSM phase of the project. Since the pipeline now uses SSM exclusively, port 22 does not need to be open. This rule should be removed (see §9, Gap #3).

**RDS Security Group (`rds_sg`)**

| Direction | Port | Protocol | Source | Purpose |
|---|---|---|---|---|
| Ingress | 3306 | TCP | `ec2_sg` | MySQL from application server only |
| Egress | All | All | `176.29.163.89/32` | Restricted outbound (see §9, Gap #4) |

> **Security Note.** The RDS egress CIDR (`176.29.163.89/32`) is a hardcoded developer IP. RDS instances that use Enhanced Monitoring need outbound access to CloudWatch. The egress rule is almost certainly misconfigured; it should target `0.0.0.0/0` or, better, route through a VPC endpoint for CloudWatch.

**Default VPC Security Group**

All ingress and egress rules are removed from the default VPC security group. This is a CIS AWS benchmark control: by locking down the default security group, any resource inadvertently launched without an explicit security group assignment cannot communicate on the network.

### 4.7 VPC Flow Logs

VPC Flow Logs capture metadata for all IP traffic flowing through the VPC's elastic network interfaces — accepted, rejected, and all traffic. Logs are delivered to the CloudWatch Log Group `/vpc/flow-logs` with a 365-day retention policy and encrypted with the customer-managed KMS key.

Flow logs provide network-level visibility that is essential for:
- Detecting unusual traffic patterns (e.g., unexpected outbound connections from the EC2 instance suggesting compromise).
- Forensic analysis following a security incident.
- Verifying that security group rules are behaving as intended (e.g., confirming that RDS traffic from unexpected sources is being rejected).

The IAM role `vpc_flow_logs_role` with `AmazonVPCFullAccess` grants the VPC Flow Logs service permission to deliver logs to CloudWatch.

---

## 5. Networking & Connectivity

### 5.1 VPC Topology

The infrastructure VPC (`10.0.0.0/16`) is divided into three subnets across the `eu-central-1` region:

| Subnet | CIDR | Availability Zone | Type | Hosts |
|---|---|---|---|---|
| Public Subnet | `10.0.1.0/24` | `eu-central-1a` | Public | EC2 application server |
| Private Subnet 1 | `10.0.2.0/24` | `eu-central-1a` | Private | RDS MySQL primary |
| Private Subnet 2 | `10.0.3.0/24` | `eu-central-1b` | Private | RDS MySQL Multi-AZ standby |

The VPC provides a /16 address space (65,536 addresses), with each subnet consuming a /24 (256 addresses, 251 usable after AWS reserves five). This headroom allows additional subnets to be added for new workload tiers without requiring VPC CIDR expansion.

### 5.2 Internet Gateway and NAT Gateway

**Internet Gateway (IGW).** An IGW is attached to the VPC and associated with the public subnet's route table (`0.0.0.0/0 → igw`). This gives resources in the public subnet bidirectional internet connectivity. The EC2 instance is placed in the public subnet with a public IP allocated (`map_public_ip_on_launch = true`), which means it is reachable directly from the internet (subject to security group rules).

**NAT Gateway.** A NAT Gateway is provisioned in the public subnet (NAT Gateways are always placed in a public subnet and use an Elastic IP for their internet-facing address). The private subnet route table routes `0.0.0.0/0` through the NAT Gateway. This gives resources in the private subnets (primarily RDS) outbound internet access for tasks such as software updates or CloudWatch metric delivery, without exposing them to inbound connections from the internet.

### 5.3 Traffic Flow Analysis

The following describes the primary traffic paths and how they are secured:

**Path 1: Internet → EC2 (HTTP/HTTPS)**
```
Internet → IGW → Public Subnet Route Table → EC2 NIC
Security Group: Port 80/443 allowed from 0.0.0.0/0
Flow Log: Accepted, recorded in /vpc/flow-logs
```

**Path 2: EC2 → RDS MySQL**
```
EC2 NIC → Private Subnet 1 Route Table (local) → RDS NIC
Security Group (EC2 SG): No egress restriction on 3306
Security Group (RDS SG): Ingress port 3306 from ec2_sg only
No NAT required — both resources are in the same VPC (local routing)
```

**Path 3: EC2 → S3 (State, Packages)**
```
EC2 NIC → S3 VPC Gateway Endpoint → S3 Service (AWS backbone)
Traffic does NOT traverse the IGW or NAT Gateway
Security Group: Egress all allowed from ec2_sg
Route Table: Prefix list for S3 routes via vpce (not via igw/nat)
```

**Path 4: EC2 → SSM Endpoint (SSM Agent heartbeat and command receipt)**
```
EC2 NIC → NAT Gateway → IGW → SSM Regional Endpoint (public)
(Alternatively, an SSM VPC Interface Endpoint would keep this on the AWS backbone)
Security Group: Egress port 443 required
```

**Path 5: GitHub Actions Runner → SSM API (`send-command`)**
```
GitHub Runner → Public Internet → AWS API Endpoint (ssm.eu-central-1.amazonaws.com)
Authentication: OIDC-derived STS credentials
No VPC-level involvement — this is a control-plane API call
```

**Path 6: RDS → CloudWatch (Enhanced Monitoring)**
```
RDS NIC → NAT Gateway → IGW → CloudWatch Endpoint (public)
Note: The RDS security group egress CIDR is currently misconfigured (176.29.163.89/32)
and may be blocking this traffic — see §9, Gap #4
```

### 5.4 S3 VPC Gateway Endpoint

An S3 VPC Gateway Endpoint is associated with both the public subnet route table and the private subnet route tables. Gateway endpoints are free, require no changes to security groups, and route S3 traffic from within the VPC across the AWS private backbone rather than through the internet.

The practical effects are:

- **Cost.** Data transfer from EC2 to S3 via a Gateway Endpoint does not incur NAT Gateway data processing charges (which are $0.045/GB in `eu-central-1`). For Terraform state reads and writes, this saving is negligible, but for any application that uses S3 for data storage it becomes significant.
- **Security.** S3 traffic never traverses the public internet, reducing the attack surface and satisfying certain compliance requirements.
- **Reliability.** The AWS backbone has higher availability SLAs than the public internet path through the NAT Gateway.

### 5.5 Subnet Isolation Rationale

**Why is RDS in private subnets?** A database instance should never be directly reachable from the internet. Placing RDS in private subnets (`10.0.2.0/24` and `10.0.3.0/24`) means there is no route from the IGW to the RDS network interface. Even if the RDS security group were misconfigured to allow inbound traffic from `0.0.0.0/0`, an attacker on the internet could not reach the instance because there is no routable path. The only ingress route to RDS is from the EC2 instance in the public subnet, and that is controlled by the security group rule restricting MySQL ingress to `ec2_sg`.

**Why is EC2 in the public subnet?** The EC2 instance serves HTTP/HTTPS traffic to internet users and must be reachable on those ports. In a more mature architecture, EC2 instances serving application traffic would be placed in private subnets behind an Application Load Balancer in the public subnet, so that the EC2 instance itself is not directly internet-reachable. The roadmap (§9) includes this improvement.

---

## 6. CI/CD Strategy

### 6.1 Pipeline Philosophy

The pipeline is designed around two principles: **sequential gating** and **declarative scoping**.

Sequential gating means each job must succeed (or at minimum complete) before the next can start. A Terraform apply can never precede a security scan. An Ansible deploy can never precede a Terraform apply. This ordering is enforced by `needs:` declarations in the workflow YAML, which GitHub Actions honours at the scheduler level — not just at the script level.

Declarative scoping means the Ansible deploy job only runs when Ansible files have actually changed (`on: push` with a `paths` filter combined with a `contains()` check on the changed files), preventing unnecessary configuration management runs when only Terraform files changed.

### 6.2 Stage 1: Checkov Security Scan

```yaml
checkov-scan:
  runs-on: ubuntu-latest
  permissions:
    security-events: write
    contents: read
```

**What it does.** Checks out the repository and runs `bridgecrewio/checkov-action` against the `./terraform` directory. Produces a SARIF-format report and uploads it as a workflow artifact.

**Key configuration decisions:**

- `soft_fail: true` — the job will not be marked as failed if Checkov finds violations. This is an intentional design choice: failing the job would also fail the entire workflow (including blocking the Terraform apply), which may be too aggressive during the project's current maturity phase. The trade-off is that a developer can push code with Checkov violations and it will still be applied. The compensating control is that the SARIF report is visible in the artifacts and should be reviewed as part of the PR process.
- `skip_check` — 15 checks are explicitly skipped with documented rationale. Each skip is a conscious decision, not an oversight.
- `output_format: sarif` — SARIF (Static Analysis Results Interchange Format) is an OASIS standard supported by GitHub Code Scanning. Switching the upload from `actions/upload-artifact` to `github/codeql-action/upload-sarif` would make these findings navigable in the Security tab.

**Observed duration:** 24 seconds (confirmed from the pipeline screenshot).

### 6.3 Stage 2: Terraform Apply

```yaml
terraform-apply:
  needs: checkov-scan
  runs-on: ubuntu-latest
```

**What it does.** Configures AWS credentials via OIDC, runs `terraform init` against the `Infrastucture` workspace with the S3 backend, applies the plan with `-auto-approve`, extracts the `instance_id` output, and polls SSM until the instance is reported as `Online` (up to 5 minutes, 30 × 10-second intervals).

**Key design decisions:**

- `-auto-approve` is used because there is no interactive terminal in CI. This is standard practice for automated pipelines. The compensating control is that all plans are implicitly visible through the applied state and the Terraform output.
- The `instance_id` output is captured into a GitHub Actions step output using `::set-output` (or the modern `$GITHUB_OUTPUT` file mechanism) and passed to the Ansible job via `needs.terraform-apply.outputs.instance_id`. This is the primary inter-job communication mechanism.
- Polling for SSM Online status is a readiness gate: it ensures the Ansible job does not attempt to `send-command` against an instance whose SSM Agent has not yet started.

**Observed duration:** 38 seconds (confirmed from the pipeline screenshot — this is very fast, indicating the RDS instance was likely already provisioned from a previous run and the apply was mostly a no-op).

### 6.4 Stage 3: Ansible Deploy

```yaml
ansible-deploy:
  needs: terraform-apply
  if: >
    needs.terraform-apply.result == 'success' &&
    (contains(github.event.commits[0].modified, 'ansible/') ||
     contains(github.event.commits[0].added, 'ansible/') ||
     github.run_attempt > 1)
```

**What it does.** Uses the `instance_id` from the Terraform stage to target SSM commands at the correct EC2 instance. For each playbook (00 through 04):

1. Encodes the playbook content in base64.
2. Sends an SSM `send-command` to write the playbook to `/opt/ansible/` on the instance.
3. Sends an SSM `send-command` to execute `ansible-playbook` with `connection: local` and `-i localhost,`.
4. Polls `get-command-invocation` for up to 5 minutes, checking for `Success` or `Failed` status.

**Why `connection: local`?** Ansible's `local` connection plugin executes tasks in a subprocess on the control node — in this case, the EC2 instance itself (since `ansible-playbook` is being executed by the SSM Agent on the instance). This means no SSH connection is opened, no inventory SSH keys are needed, and Ansible's own networking stack is not involved. The SSM send-command is the sole transport mechanism.

**Observed duration:** 1 minute 56 seconds (confirmed from the pipeline screenshot).

### 6.5 Pipeline Timing and Total Duration

Based on the observed successful run:

| Stage | Duration |
|---|---|
| Checkov Scan | 24s |
| Terraform Apply | 38s |
| Ansible Deploy | 1m 56s |
| **Total** | **~3 minutes** |

The Ansible deploy duration of 1m 56s across five playbooks averages approximately 23 seconds per playbook, well within the 5-minute polling window per playbook.

### 6.6 SARIF and Security Visibility

SARIF (Static Analysis Results Interchange Format) is an open standard (OASIS SARIF TC) for representing the output of static analysis tools. GitHub natively understands SARIF and can ingest it into the Security → Code Scanning tab when uploaded via `github/codeql-action/upload-sarif`. In Code Scanning, findings can be:

- Triaged (assigned severity and state)
- Dismissed with a reason (false positive, used in test, etc.)
- Assigned to specific developers
- Tracked over time (when were they introduced, when were they fixed)
- Surfaced in pull request annotations

Currently the project uploads the SARIF file as a plain workflow artifact (accessible from the Actions tab of the run). This provides the raw data but none of the GitHub Security workflow integrations. Migrating to `upload-sarif` is one of the highest-value low-effort improvements available (see §9).

---

## 7. Disaster Recovery & Scalability

### 7.1 Terraform State Protection

Terraform state is the source of truth for what AWS resources exist and how they are configured. Loss or corruption of state makes Terraform unable to manage existing resources (it would treat them as new on the next apply). The following controls protect the state:

**S3 Versioning.** The state bucket has versioning enabled. Every `terraform apply` creates a new version of the state file. In the event of state corruption or an erroneous apply, the previous state version can be retrieved from S3 and used to restore the working state.

**DynamoDB State Locking.** The `terraform-lock-table-yazan` DynamoDB table implements pessimistic locking. Before any Terraform operation that modifies state (`apply`, `destroy`, `import`), Terraform writes a lock record to DynamoDB. If another Terraform process attempts to acquire the lock while it is held, it will fail with a lock acquisition error. This prevents concurrent applies from producing inconsistent state.

**S3 Public Access Block.** All four public access block settings are enabled on the state bucket, preventing the state file from being made publicly accessible through bucket policy or ACL changes.

**S3 Bucket Policy.** The bucket policy enforces `aws:SecureTransport` (TLS-only access). Any request made over plain HTTP is denied.

**Cross-Region Replication.** The state bucket is configured for cross-region replication to a bucket in `us-east-2` (Ohio). In the event of a regional outage affecting `eu-central-1`, the replicated bucket in `us-east-2` contains a copy of all state versions and can be used as the backend by updating the backend configuration.

> **Current Status.** The cross-region replication configuration in `bootstrap/main.tf` references a `provider = aws.us-east-2` alias that is not declared in the workspace. This means the bootstrap apply will fail unless the alias is added. See §9, Gap #1. The replication intent is architecturally correct; only the implementation has a missing provider declaration.

**SNS Notification.** An SNS topic is configured to receive bucket event notifications for the state bucket. This can be subscribed to by operations teams to receive alerts on state bucket activity (reads, writes, deletes).

### 7.2 RDS Multi-AZ

Amazon RDS Multi-AZ is a high-availability feature that maintains a **synchronous standby replica** of the primary database instance in a second Availability Zone. In this project:

- The primary RDS MySQL instance runs in `eu-central-1a` (Private Subnet 1, `10.0.2.0/24`).
- The standby replica is maintained in `eu-central-1b` (Private Subnet 2, `10.0.3.0/24`).

**How Multi-AZ works.** RDS synchronously replicates all writes from the primary instance to the standby before acknowledging the write to the application. This means the standby is always current — there is no replication lag for the standby (unlike read replicas, which use asynchronous replication).

**Failover.** In the event of a failure (AZ outage, hardware failure, or manual reboot with failover), RDS automatically promotes the standby to primary and updates the DB endpoint's DNS record to point to the new primary. Applications using the RDS endpoint experience a brief interruption (typically 60–120 seconds) while the DNS update propagates. No manual intervention is required.

**What Multi-AZ does not provide.** Multi-AZ is a high-availability mechanism, not a read scaling mechanism. The standby cannot serve read traffic. For read scaling, a Read Replica (asynchronous replication) would be added alongside Multi-AZ, not instead of it.

**RDS Deletion Protection.** `deletion_protection = true` prevents the RDS instance from being deleted via Terraform or the AWS Console without explicitly disabling deletion protection first. This is a safeguard against accidental data loss from `terraform destroy`.

**RDS Enhanced Monitoring.** `monitoring_interval = 60` (seconds) with `monitoring_role_arn` set enables Enhanced Monitoring, which publishes OS-level metrics (CPU, memory, disk I/O, network) from a monitoring agent running inside the DB instance to CloudWatch. This provides visibility into resource utilisation that would otherwise be invisible to standard CloudWatch RDS metrics (which come from the hypervisor, not the DB instance OS).

### 7.3 Recovery Time and Recovery Point Objectives

| Component | RTO | RPO | Mechanism |
|---|---|---|---|
| Terraform State | ~minutes | Near-zero (last version) | S3 versioning + CRR |
| RDS Database | 60–120s | Near-zero (synchronous) | Multi-AZ automatic failover |
| EC2 Application | Manual re-apply | N/A (stateless) | `terraform apply` + Ansible |

The EC2 instance is stateless (application state lives in RDS). In a failure scenario, a new EC2 instance can be provisioned by running `terraform apply` and the Ansible playbooks. The pipeline exists precisely to make this recovery fast and repeatable.

### 7.4 Current Scalability Posture

The current architecture is deliberately minimal (`t2.micro` EC2, `db.t3.micro` RDS) and suitable for a development or demonstration environment. The following scalability constraints should be understood before promoting to production:

- **Single EC2 instance.** There is no Auto Scaling Group, no Application Load Balancer, and no health check automation. A failed EC2 instance requires manual intervention.
- **No RDS Read Replica.** All database traffic (reads and writes) hits the primary instance. For read-heavy workloads, a read replica would distribute load.
- **`t2.micro` burstable performance.** The EC2 instance type uses CPU credits. Under sustained CPU load, credits are exhausted and performance drops to the baseline rate (10% of a vCPU for `t2.micro`). `t3.micro` and above use the newer Nitro-based credit model with better baseline performance.

---

## 8. Operational Excellence

### 8.1 CloudWatch Log Groups

Two CloudWatch Log Groups are created:

| Log Group | Source | Retention | Encryption |
|---|---|---|---|
| `/vpc/flow-logs` | VPC Flow Logs | 365 days | Customer-managed KMS CMK |
| (CloudWatch Agent logs) | EC2 CloudWatch Agent | Per-agent config | AWS-managed |

The 365-day retention on VPC Flow Logs satisfies common security and compliance requirements that mandate network traffic logs be retained for at least one year.

### 8.2 VPC Flow Log Analysis

VPC Flow Logs in CloudWatch can be queried using CloudWatch Logs Insights. Example queries:

**Find rejected traffic targeting the RDS port (3306):**
```
fields @timestamp, srcAddr, dstAddr, dstPort, action
| filter dstPort = 3306 and action = "REJECT"
| sort @timestamp desc
| limit 50
```

**Identify top talkers by source IP:**
```
fields srcAddr, bytes
| stats sum(bytes) as totalBytes by srcAddr
| sort totalBytes desc
| limit 10
```

**Detect unusual outbound connections from EC2:**
```
fields @timestamp, srcAddr, dstAddr, dstPort
| filter srcAddr = "10.0.1.x" and dstPort not in [80, 443, 3306]
| sort @timestamp desc
```

These queries enable security operations teams to perform continuous monitoring and respond to anomalies without requiring a separate log aggregation platform.

### 8.3 CloudWatch Agent on EC2

The CloudWatch Agent is installed on the EC2 instance during the `user_data` bootstrap phase. The agent enables collection of:

- **System metrics** not available from the EC2 hypervisor: memory utilisation, disk utilisation, swap usage, per-process metrics.
- **Custom application logs**: Nginx access and error logs, PHP-FPM logs, application logs — published to CloudWatch Log Groups defined in the agent configuration.

The agent is installed via:
```bash
wget https://s3.amazonaws.com/amazoncloudwatch-agent/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb
dpkg -i amazon-cloudwatch-agent.deb || true
```

> **Operational note.** The `|| true` after `dpkg -i` suppresses installation failures silently. If the CloudWatch Agent fails to install, no metrics or logs from the EC2 instance will reach CloudWatch, but the `user_data` script will proceed without error. Removing `|| true` and adding explicit status checks would make agent installation failures visible.

### 8.4 Recommended CloudWatch Alarms

The following alarms are not currently configured but are recommended for production readiness:

| Alarm | Metric | Threshold | Action |
|---|---|---|---|
| EC2 CPU High | `CPUUtilization` | > 80% for 5 min | SNS notification |
| EC2 Memory High | `mem_used_percent` (CW Agent) | > 85% for 5 min | SNS notification |
| RDS CPU High | `CPUUtilization` | > 80% for 5 min | SNS notification |
| RDS Free Storage Low | `FreeStorageSpace` | < 5 GB | SNS notification |
| RDS Connection Count High | `DatabaseConnections` | > 80% of max | SNS notification |
| VPC Flow Log Anomaly | Custom metric filter on REJECT | Spike in rejections | SNS notification |

### 8.5 SSM Session Manager as an Operations Channel

Beyond its role in CI/CD Ansible delivery, SSM Session Manager provides a secure, audited, browser-based or CLI-based terminal session to EC2 instances — with no SSH, no key pairs, and no open port 22. Operators can run:

```bash
# Open an interactive session
aws ssm start-session \
  --target <instance-id> \
  --region eu-central-1

# Run a one-off command
aws ssm send-command \
  --instance-ids <instance-id> \
  --document-name "AWS-RunShellScript" \
  --parameters 'commands=["systemctl status nginx"]' \
  --region eu-central-1
```

All session activity is logged to CloudWatch Logs (if the SSM Session Manager preferences are configured to do so). This provides a complete audit trail of operator access — who connected, when, and what commands were run.

---

## 9. Known Gaps & Remediation Roadmap

The following gaps were identified during architecture review. They are listed in priority order based on security impact.

| # | Gap | Severity | Category | Remediation |
|---|---|---|---|---|
| 1 | Bootstrap `aws.us-east-2` provider alias undeclared; bootstrap will fail to apply | **Critical** | Correctness | Declare `provider "aws" { alias = "us-east-2"; region = "us-east-2" }` in `bootstrap/backend.tf` |
| 2 | SSH ingress rule (port 22) left open from pre-SSM phase; no longer needed | **High** | Security | Remove `aws_security_group_rule` for port 22 ingress from `security.tf` |
| 3 | RDS egress CIDR (`176.29.163.89/32`) is a hardcoded developer IP; likely blocks CloudWatch Enhanced Monitoring traffic | **High** | Security / Correctness | Change RDS egress to `0.0.0.0/0` or route via a CloudWatch VPC Interface Endpoint |
| 4 | `user_data` shebang has leading space (`<<-EOF` strips tabs, not spaces); script may not execute as bash | **High** | Correctness | Remove leading whitespace from `#!/bin/bash` line in `main.tf` |
| 5 | `pip3 install boto3 botocore` fails on Ubuntu 24.04 (PEP 668); if `set -e` is active, `user_data` may abort before SSM Agent starts | **High** | Correctness | Add `--break-system-packages` flag or use a venv; or remove the pip3 step (boto3 is not needed for SSM-mode Ansible) |
| 6 | `dpkg -i amazon-cloudwatch-agent.deb \|\| true` silently ignores installation failures | **Medium** | Observability | Remove `\|\| true`; add explicit success check |
| 7 | RDS `backup_retention_period` not set (defaults to 0 — backups disabled); `CKV_AWS_24` is skipped | **Medium** | Data Protection | Set `backup_retention_period = 7` in `main.tf` |
| 8 | AWS account ID (`583067667495`) hardcoded in `deploy.yml`, `security.tf` | **Medium** | Portability | Use a GitHub Actions variable (`vars.AWS_ACCOUNT_ID`) or Terraform `data.aws_caller_identity` |
| 9 | Checkov SARIF uploaded as workflow artifact; not surfaced in GitHub Security tab | **Medium** | Visibility | Replace `actions/upload-artifact` with `github/codeql-action/upload-sarif` |
| 10 | `security-events: write` permission declared but unused | **Low** | Least Privilege | Remove or use it (see Gap #9) |
| 11 | `t2.micro` does not support EBS optimization; `ebs_optimized = true` silently ignored | **Low** | Performance | Migrate to `t3.micro` |
| 12 | `.terraform/providers/` directories (including 718 MB Windows binaries) committed to Git | **Low** | Repository Hygiene | `git rm -r --cached terraform/*/\.terraform/`; history-rewrite with `git filter-repo` |
| 13 | EC2 egress rule has `from_port = 22, to_port = 22, protocol = "-1"`; ports are ignored with `-1` | **Low** | Code Quality | Set `from_port = 0, to_port = 0` for consistency |
| 14 | Nginx playbook installs package `ngnix` (typo); correct name is `nginx` | **Low** | Correctness | Fix typo in `02_install_ngnix.yml` |
| 15 | No SSM VPC Interface Endpoints; SSM traffic traverses the public internet via NAT | **Low** | Security | Add Interface Endpoints for `ssm`, `ssmmessages`, `ec2messages` to eliminate public internet exposure |

---

*This document reflects the architecture as committed to the repository at the time of analysis. It should be updated whenever significant infrastructure changes are made.*

# Secure IaC Pipeline

![Terraform](https://img.shields.io/badge/Terraform-5.x-7B42BC?logo=terraform)
![AWS](https://img.shields.io/badge/AWS-eu--central--1-FF9900?logo=amazon-aws)
![Ansible](https://img.shields.io/badge/Ansible-Playbooks-EE0000?logo=ansible)
![GitHub Actions](https://img.shields.io/badge/CI%2FCD-GitHub%20Actions-2088FF?logo=github-actions)
![Checkov](https://img.shields.io/badge/Security-Checkov-4285F4)
![License](https://img.shields.io/badge/License-Unspecified-lightgrey)

---

## Overview

**Secure IaC Pipeline** is a production-grade, security-first Infrastructure as Code (IaC) project that provisions and configures a complete AWS cloud environment using Terraform and Ansible, orchestrated through a fully automated GitHub Actions CI/CD pipeline.

The pipeline enforces a **shift-left security model**: every infrastructure change is statically scanned by [Checkov](https://www.checkov.io/) before any cloud resource is created. Only after a clean (or explicitly skipped) security scan does Terraform apply the infrastructure, followed by Ansible configuration management delivered safely over **AWS Systems Manager (SSM)** — eliminating the need for open SSH ports or stored SSH keys in CI.

The project is structured in two Terraform workspaces:

- **Bootstrap** — creates the remote state backend (S3 + DynamoDB) that all other Terraform workspaces depend on.
- **Infrastructure** — provisions the full application environment: VPC, subnets, EC2, RDS MySQL, IAM roles, KMS keys, security groups, VPC Flow Logs, and CloudWatch monitoring.

![Logical Flow](./Docs/Simplified_architecture_overview.png)

---

## Features

- **Three-stage CI/CD pipeline** (Security Scan → Terraform Apply → Ansible Deploy) with strict job dependency ordering.
- **Checkov static analysis** of all Terraform code before any `apply`, with SARIF report upload to GitHub Security tab.
- **Keyless AWS authentication** via GitHub OIDC (`id-token: write`) — no long-lived AWS access keys stored in GitHub Secrets.
- **Remote Terraform state** stored in a versioned, encrypted, publicly-blocked S3 bucket with DynamoDB state locking.
- **Cross-region S3 state replication** (`eu-central-1` → `us-east-2`) for disaster recovery.
- **Encrypted EBS root volume** and **IMDSv2-enforced** EC2 instance metadata.
- **Multi-AZ RDS MySQL** with storage encryption, IAM database authentication, deletion protection, and Enhanced Monitoring.
- **Database credentials managed by AWS Secrets Manager** — credentials are never stored in Terraform variables or `.tfvars` files.
- **VPC Flow Logs** shipped to CloudWatch Logs with a 365-day retention policy.
- **VPC Endpoints** (S3 Gateway, RDS, SSM, CloudWatch Logs Interface) to keep AWS service traffic off the public internet.
- **Default VPC security group locked down** (no ingress or egress).
- **SSM-based Ansible delivery** — playbooks are base64-encoded and uploaded via `aws ssm send-command`, then executed in order on the EC2 instance with no inbound SSH required.
- **KMS keys with automatic rotation** for S3 buckets, SNS, DynamoDB, and CloudWatch Logs encryption.
- **CloudWatch Agent** bootstrapped on the EC2 instance via `user_data`.

---

## Tech Stack

| Layer | Technology | Version |
|---|---|---|
| IaC Provisioning | [Terraform](https://www.terraform.io/) | `~> 5.0` (AWS Provider `5.100.0`) |
| Cloud Provider | AWS | eu-central-1 (primary) |
| Configuration Management | [Ansible](https://www.ansible.com/) | Latest (installed on EC2 at runtime) |
| CI/CD | [GitHub Actions](https://github.com/features/actions) | — |
| Security Scanning | [Checkov](https://www.checkov.io/) (`bridgecrewio/checkov-action`) | `master` |
| State Backend | AWS S3 + DynamoDB | — |
| Secret Management | AWS Secrets Manager | — |
| Remote Access | AWS Systems Manager (SSM) | — |
| Monitoring | AWS CloudWatch + CloudWatch Agent | — |
| Encryption | AWS KMS | — |
| OS (EC2) | Ubuntu 24.04 LTS | `ami-0faab6bdbac9486fb` |
| Database | Amazon RDS MySQL | `db.t3.micro` |

![Detailed Architecture](./Docs/Secure_IaC_detailed_architecture.png)

---

## Project Structure


```

01-Secure IaC Pipeline/
├── .github/
│   └── workflows/
│       └── deploy.yml              # Main CI/CD pipeline (3 jobs)
├── ansible/
│   └── playbooks/
│       ├── 00-base-setup.yml       # apt update
│       ├── 01_install_git.yml      # Install Git
│       ├── 02_install_ngnix.yml    # Install & enable Nginx, open port 80
│       ├── 03_install_php.yml      # Install php-fpm, php-mysql, php-cli, php-common
│       └── 04_install_unzip.yml    # Install unzip
├── terraform/
│   ├── bootstrap/                  # MUST be applied first — creates state backend
│   │   ├── backend.tf              # Remote state config for bootstrap workspace
│   │   └── main.tf                 # S3 backend, DynamoDB state locking, cross-region replication, SNS notifications
│   └── Infrastucture/              # Main application infrastructure
│       ├── provider.tf             # AWS provider + S3 backend config
│       ├── variables.tf            # aws_region, instance_type
│       ├── main.tf                 # EC2 instance + RDS MySQL
│       ├── network.tf              # VPC, subnets, IGW, NAT GW, route tables, flow logs, S3 endpoint
│       ├── security.tf             # IAM roles, security groups, KMS keys
│       ├── secrets.tf              # AWS Secrets Manager data source for DB credentials
│       └── outputs.tf              # server_ip, ec2_public_ip, db_host, db_private_ip, instance_id
├── Docs/                           # Documentation directory
├── .gitignore
└── readme.md                       # Main documentation file

```

### Key File Descriptions

| File | Purpose |
|---|---|
| `.github/workflows/deploy.yml` | Defines the complete CI/CD pipeline across three sequential jobs |
| `terraform/bootstrap/main.tf` | Provisions the S3 state bucket (versioned, encrypted, replicated), access-log bucket, DynamoDB lock table, and SNS bucket-event topic |
| `terraform/Infrastucture/main.tf` | Defines the EC2 application server and RDS MySQL database instance |
| `terraform/Infrastucture/network.tf` | Full VPC topology: public subnet, two private subnets, IGW, NAT Gateway, route tables, VPC flow logs, and VPC endpoints |
| `terraform/Infrastucture/security.tf` | EC2 and RDS security groups and rules, IAM roles and policy attachments, KMS keys for S3, SNS, DynamoDB, and CloudWatch |
| `terraform/Infrastucture/secrets.tf` | Reads database credentials at apply time from AWS Secrets Manager — no plaintext passwords in code |
| `terraform/Infrastucture/variables.tf` | `aws_region` (default `eu-central-1`) and `instance_type` (default `t2.micro`) |
| `terraform/Infrastucture/outputs.tf` | Exposes instance_id for SSM-based Ansible deployment |
| `ansible/playbooks/` | Idempotent Ansible plays executed sequentially via AWS SSM (no SSH required) |

---

## CI/CD Pipeline Status

![Pipeline Success](./Docs/github_actions_pipeline_success.png)

---

## Prerequisites

Before cloning or running this project, ensure you have the following:

### Local / Developer Workstation

| Tool | Minimum Version | Notes |
|---|---|---|
| [Terraform CLI](https://developer.hashicorp.com/terraform/downloads) | `>= 1.3` | Must be compatible with AWS provider `~> 5.0` |
| [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2.html) | v2 | Required for bootstrap and manual operations |
| Git | Any recent | — |

### AWS Account Requirements

- An AWS account with permissions to create IAM roles, S3 buckets, DynamoDB tables, EC2, RDS, VPC resources, KMS keys, CloudWatch Log Groups, and Secrets Manager secrets.
- An **AWS IAM OIDC Identity Provider** configured for GitHub Actions (see [AWS OIDC guide](https://docs.github.com/en/actions/deployment/security-hardening-your-deployments/configuring-openid-connect-in-amazon-web-services)).
- An IAM Role named `github-to-aws-ocid` (referenced in `deploy.yml` and `security.tf`) with a trust policy allowing GitHub Actions to assume it.

### GitHub Repository Requirements

- The repository must be hosted on GitHub (public or private).
- GitHub Actions must be enabled.
- The `id-token: write` permission must be allowed at the repository or organization level.

> **No AWS access key secrets are required in GitHub Secrets.** Authentication is handled entirely via OIDC token exchange.

---

## Installation

### 1. Clone the Repository

```bash
git clone [https://github.com/Yazan-tech/Secure-IaC-Pipeline.git](https://github.com/Yazan-tech/Secure-IaC-Pipeline.git)
cd Secure-IaC-Pipeline

```

### 2. Bootstrap the Remote State Backend

The bootstrap workspace creates the S3 bucket and DynamoDB table that all subsequent Terraform workspaces use as their backend. **This step must be performed once, manually, before any other Terraform or CI/CD run.**

```bash
cd terraform/bootstrap

# Initialize with a local backend (bootstrap has no remote backend yet)
terraform init

# Review the plan
terraform plan

# Apply — this creates the S3 bucket and DynamoDB lock table
terraform apply

```

After `apply` completes successfully, the remote backend is available and all other workspaces can use it.

### 3. Create the Database Secret in AWS Secrets Manager

Before applying the Infrastructure workspace, manually create the secret that Terraform reads via `secrets.tf`:

```bash
aws secretsmanager create-secret \
  --name "rds-db-secret" \
  --region eu-central-1 \
  --secret-string '{"username":"<YOUR_DB_USERNAME>","password":"<YOUR_DB_PASSWORD>"}'

```

Replace `<YOUR_DB_USERNAME>` and `<YOUR_DB_PASSWORD>` with your desired RDS credentials.

### 4. Configure the GitHub OIDC Role

Create (or verify) the `github-to-aws-ocid` IAM role in your AWS account with a trust policy scoped to your GitHub repository. The role ARN referenced in `deploy.yml` is:

```
arn:aws:iam::<YOUR_ACCOUNT_ID>:role/github-to-aws-ocid

```

> **Note:** The AWS account ID is dynamically resolved via `data.aws_caller_identity.current` in Terraform. Update the hardcoded ARN in `deploy.yml` to match your own AWS account ID before first run.

### 5. Trigger the Pipeline

Push to the `main` branch to trigger the full three-stage CI/CD pipeline:

```bash
git add .
git commit -m "Initial deployment"
git push origin main

```

---

## Environment Variables

No environment variables are set in `.env` files or GitHub Secrets for this project. All configuration is handled through Terraform variables, the AWS provider's OIDC credential chain, and AWS Secrets Manager.

### Terraform Variables

| Variable | Default | Description |
| --- | --- | --- |
| `aws_region` | `eu-central-1` | AWS region for all infrastructure resources |
| `instance_type` | `t2.micro` | EC2 instance type for the application server |

Variables can be overridden at apply time:

```bash
terraform apply -var="instance_type=t3.small" -var="aws_region=eu-west-1"

```

### GitHub Actions Context Variables (auto-populated by the runner)

| Variable | Source | Description |
| --- | --- | --- |
| `INSTANCE_ID` | Terraform output | EC2 instance ID extracted after `terraform apply` and passed to the Ansible job |
| AWS credentials | OIDC token exchange | Automatically injected by `aws-actions/configure-aws-credentials@v4` |

---

## Configuration

### AWS Region

The primary region is `eu-central-1` (Frankfurt), configured in both `variables.tf` and hardcoded in `bootstrap/backend.tf`. The S3 state replica is in `us-east-2` (Ohio).

To deploy to a different region, update:

1. `variable "aws_region"` default in `terraform/Infrastucture/variables.tf`
2. `region` in `terraform/bootstrap/backend.tf`
3. `region` in `terraform/Infrastucture/provider.tf`
4. `aws-region` in `.github/workflows/deploy.yml`
5. The AMI ID in `main.tf` (Ubuntu 24.04 AMIs are region-specific)

### EC2 AMI

The EC2 instance uses Ubuntu 24.04 LTS AMI `ami-0faab6bdbac9486fb` (eu-central-1). To deploy in another region, replace this AMI ID with the correct Ubuntu 24.04 AMI for that region from the [Ubuntu AMI Locator](https://cloud-images.ubuntu.com/locator/ec2/).

### Checkov Skip List

Certain Checkov rules are intentionally skipped in the pipeline and documented inline in `bootstrap/main.tf`. The skip list in `deploy.yml` is:

| Check ID | Reason |
| --- | --- |
| `CKV_AWS_144` | Cross-Region Replication requires dedicated IAM role, replication rule configuration, and multi-region KMS key management. The state bucket is backed up via S3 versioning and CI/CD pipeline state recovery, making CRR operationally complex and cost-prohibitive for this non-critical bootstrap infrastructure. |
| `CKV_AWS_18` | Access logging requires separate Athena/QuickSight log analysis pipeline, lifecycle management for log retention, and additional cost overhead. The state bucket is accessed exclusively via Terraform CI/CD pipeline with audit trails captured in CloudTrail, making dedicated S3 access logging redundant and operationally burdensome. |
| `CKV_AWS_28` | Point-in-Time Recovery for DynamoDB incurs continuous backup storage costs and extended restore timeframes. The lock table is exclusively used for Terraform state locking with no persistent data; accidental deletion is recoverable by recreating the table and re-running terraform init, making PITR economically unjustified for this ephemeral infrastructure component. |
| `CKV_AWS_16` | RDS storage encryption enabled via AWS-managed encryption; no custom CMK required due to non-regulated workload classification |
| `CKV_AWS_24` | Automated backups intentionally disabled for cost optimization in non-production environment; data durability is partially ensured via infrastructure reproducibility and S3 state versioning |
| `CKV_AWS_130` | EC2 instances are deployed within VPC by default; explicit validation redundant as all resources are VPC-scoped via Terraform network module |
| `CKV2_AWS_6` | Public access block intentionally configured at bucket level where required; other buckets are internal-only and protected via IAM and VPC controls. |
| `CKV_AWS_158` | RDS encryption handled via AWS-managed encryption at rest (storage_encrypted = true), no custom CMK required for db.t3.micro non-critical workload. |

---

## Running Locally

> Running Terraform locally requires the bootstrap to have been applied and the remote state backend to exist.

```bash
# Infrastructure workspace
cd terraform/Infrastucture

# Configure AWS credentials (if not using OIDC locally, use a profile or environment variables)
export AWS_PROFILE=your-profile

# Initialize — downloads the AWS provider and configures the S3 backend
terraform init

# Validate syntax
terraform validate

# Preview changes
terraform plan

# Apply
terraform apply

```

---

## Database Setup

The project provisions an Amazon RDS MySQL instance with the following configuration:

| Setting | Value |
| --- | --- |
| Engine | MySQL |
| Instance Class | `db.t3.micro` |
| Allocated Storage | 20 GB |
| Multi-AZ | Enabled |
| Storage Encryption | Enabled (AWS managed key) |
| IAM Database Authentication | Enabled |
| Enhanced Monitoring | Enabled (60-second interval) |
| CloudWatch Logs | `general`, `error`, `slowquery` |
| Deletion Protection | Enabled |
| Subnet Group | `private-subnet-1` + `private-subnet-2` |

### Credentials

Database credentials (`username` and `password`) are **not** stored in Terraform code or `.tfvars` files. They are fetched at apply time from AWS Secrets Manager:

* Secret name: `rds-db-secret`
* Secret format: `{"username": "...", "password": "..."}`

You must create this secret in Secrets Manager **before** running `terraform apply` on the Infrastructure workspace (see [Installation](https://www.google.com/search?q=%23installation), Step 3).

### Access

The RDS instance is placed in private subnets and its security group only accepts MySQL (port 3306) traffic from the EC2 application security group. There is no direct public access.

---

## API Documentation

This project does not expose any application-level APIs.

The repository focuses on infrastructure provisioning (IaC) using Terraform and configuration management using Ansible. While Nginx and PHP-FPM are installed on the EC2 instance, no application layer (routes, controllers, or services) is deployed as part of this project.

---

## Usage Examples

### Triggering the Full Pipeline

```bash
# Any push to main triggers: Checkov → Terraform Apply → Ansible Deploy
git push origin main

```

### Applying Infrastructure Manually

```bash
cd terraform/Infrastucture
terraform init
terraform apply -auto-approve

```

### Running a Single Ansible Playbook Manually via SSM

```bash
INSTANCE_ID="i-0abc123def456"

aws ssm send-command \
  --instance-ids "$INSTANCE_ID" \
  --document-name "AWS-RunShellScript" \
  --parameters 'commands=["ansible-playbook /opt/ansible/02_install_ngnix.yml -c local -i localhost, -v"]' \
  --region eu-central-1

```

### Querying Terraform Outputs

```bash
cd terraform/Infrastucture
terraform output instance_id
terraform output ec2_public_ip
terraform output db_host

```

### Destroying Infrastructure

```bash
# Remove deletion protection from RDS first (required before destroy)
aws rds modify-db-instance \
  --db-instance-identifier <db-instance-id> \
  --no-deletion-protection \
  --apply-immediately \
  --region eu-central-1

cd terraform/Infrastucture
terraform destroy

```

> **Warning:** The bootstrap workspace (S3 + DynamoDB) should be destroyed **last**, after all workspaces using that backend have been destroyed.

---

## Development Workflow

```
┌─────────────────────────────────────────────────────────────┐
│                   Developer Workflow                        │
│                                                             │
│  1. Branch from main                                        │
│  2. Edit Terraform (.tf) or Ansible (.yml) files            │
│  3. Run `terraform validate` and `terraform plan` locally   │
│  4. Open Pull Request → peer review                         │
│  5. Merge to main → GitHub Actions triggers automatically   │
│     ├── Job 1: Checkov security scan (SARIF uploaded)       │
│     ├── Job 2: terraform apply (if scan passes)             │
│     └── Job 3: Ansible deploy via SSM (if TF succeeds       │
│                AND ansible/ files were changed)             │
└─────────────────────────────────────────────────────────────┘

```

### Ansible Deploy Trigger Condition

The `ansible-deploy` job runs only when:

* `terraform-apply` succeeded **AND**
* Files in `ansible/` were added, modified, or removed in the commit, **OR** the workflow is being re-run (`github.run_attempt > 1`).

This prevents unnecessary Ansible runs when only Terraform files changed.

---

## Testing

**Could not determine from repository analysis.** No automated test framework (e.g., Terratest, Kitchen-Terraform, pytest-testinfra) is configured in the repository.

The pipeline's current validation strategy is:

1. **Terraform `validate**` — implicit during `terraform init` + `apply`.
2. **Checkov static analysis** — catches misconfigurations before apply.
3. **SSM command status polling** — each Ansible playbook's exit code is checked; the pipeline fails if any playbook returns a non-zero status.

**Recommended additions** (not currently implemented):

* Terratest for infrastructure integration tests.
* `ansible-lint` in the CI pipeline before uploading playbooks.
* `tflint` for Terraform linting beyond what Checkov provides.

---

## Build for Production

This project does not have a traditional "build" step. The CI/CD pipeline itself constitutes the production deployment process. To promote changes to production:

1. Merge your feature branch to `main`.
2. Monitor the GitHub Actions workflow run.
3. Verify all three jobs complete with a green status.
4. Confirm the EC2 instance appears in the AWS Console as running.
5. Confirm SSM reports the instance as `Online`.

---

## Deployment

### Automated (Recommended)

Push to `main`. The pipeline handles everything in order:

```
push to main
  └─▶ [Job 1] checkov-scan
        └─▶ [Job 2] terraform-apply  (needs: checkov-scan)
              ├── terraform init
              ├── terraform apply -auto-approve
              ├── Extract instance_id output
              └── Wait for SSM Online (up to 5 minutes)
                    └─▶ [Job 3] ansible-deploy  (needs: terraform-apply)
                          ├── Install Ansible on EC2 via SSM
                          ├── Upload all playbooks to /opt/ansible/
                          └── Run playbooks in order (00 → 04)

```

### Manual Deployment

See [Running Locally](https://www.google.com/search?q=%23running-locally) for Terraform, and [Usage Examples](https://www.google.com/search?q=%23usage-examples) for running Ansible via SSM.

### Architecture Diagram

```
GitHub Actions Runner (ubuntu-latest)
│
├── [OIDC] ──▶ AWS IAM Role: github-to-aws-ocid
│
├── terraform apply
│   └── Creates:
│       ├── VPC (10.0.0.0/16) + Flow Logs → CloudWatch
│       │   ├── Public Subnet (10.0.1.0/24) + IGW + NAT GW
│       │   ├── Private Subnet 1 (10.0.2.0/24)
│       │   └── Private Subnet 2 (10.0.3.0/24)
│       ├── EC2 (Ubuntu 24.04, t2.micro, private subnet)
│       │   ├── SSM Agent (user_data)
│       │   ├── CloudWatch Agent (user_data)
│       │   ├── IAM Role: EC2AppRole (SSM + S3RO + CWAgent)
│       │   └── Security Group: HTTP/HTTPS in, no SSH
│       ├── VPC Endpoints (RDS, SSM, Logs Interface + S3 Gateway)
│       └── RDS MySQL (db.t3.micro, multi-AZ, private subnets)
│           └── Credentials from Secrets Manager: rds-db-secret
│
└── aws ssm send-command ──▶ EC2 Instance
        └── ansible-playbook (local connection)
            ├── 00: apt update
            ├── 01: install git
            ├── 02: install nginx + UFW port 80
            ├── 03: install php-fpm, php-mysql, php-cli, php-common
            └── 04: install unzip

```

---

## Troubleshooting

### `terraform apply` fails with "NoCredentialProviders"

The OIDC role assumption failed. Verify:

* The `github-to-aws-ocid` IAM role exists in your AWS account.
* The role's trust policy includes `token.actions.githubusercontent.com` as a trusted principal.
* The role ARN in `deploy.yml` matches your account ID.

### Ansible deploy job is skipped

The `ansible-deploy` job only runs if `ansible/` files were changed in the triggering commit. To force a run, either:

* Touch a file in `ansible/playbooks/`, or
* Re-run the failed workflow from the GitHub Actions UI (sets `run_attempt > 1`).

### SSM wait times out (instance doesn't come Online)

* Verify the EC2 instance was created (check AWS Console → EC2).
* Check that the `user_data` script ran correctly (EC2 → Actions → Get System Log).
* Verify the IAM role `EC2AppRole` has the `AmazonSSMManagedInstanceCore` policy attached.
* Ensure the EC2 security group allows outbound HTTPS (port 443) for SSM to communicate with the VPC Endpoint.

### Nginx playbook fails (package `ngnix` not found)

There is a known typo in `02_install_ngnix.yml`: the package name is `ngnix` (misspelled) instead of `nginx`. The first task (install) will fail with "E: Unable to locate package ngnix", though the subsequent `service` and `ufw` tasks reference `nginx` correctly. Fix by correcting the package name:

```yaml
# In ansible/playbooks/02_install_ngnix.yml, change:
name: ngnix
# To:
name: nginx

```

### RDS `terraform destroy` fails with deletion protection

RDS deletion protection is enabled by design. Before destroying, disable it:

```bash
aws rds modify-db-instance \
  --db-instance-identifier <your-db-identifier> \
  --no-deletion-protection \
  --apply-immediately \
  --region eu-central-1

```

### Checkov scan blocks deployment

Review the SARIF report uploaded to the GitHub Security tab (Code Scanning Alerts). If a finding is acceptable, add the check ID to the `skip_check` list in `deploy.yml`. Document the reason in a comment in the relevant `.tf` file, following the pattern in `bootstrap/main.tf`.

### `.terraform/` provider cache committed to repository

The `.gitignore` correctly excludes `.terraform/` directories, but the repository currently contains committed `.terraform/providers/` directories (including a Windows `terraform-provider-aws_v5.100.0_x5.exe`). These should be removed from version history:

```bash
git rm -r --cached terraform/bootstrap/.terraform/
git rm -r --cached terraform/Infrastucture/.terraform/
git commit -m "Remove committed provider cache from version control"
git push origin main

```

---

## Contributing

1. Fork the repository.
2. Create a feature branch: `git checkout -b feature/your-feature-name`.
3. Make your changes and run `terraform validate` and `terraform fmt` before committing.
4. Run Checkov locally to catch any new findings: `checkov -d ./terraform --framework terraform`.
5. Open a pull request against `main` with a clear description of the change.
6. Ensure all GitHub Actions checks pass on your PR.

### Code Style

* Terraform: follow [HashiCorp's style guide](https://developer.hashicorp.com/terraform/language/syntax/style). Run `terraform fmt -recursive` before committing.
* Ansible: prefix task names with a brief description. Use `become: true` at the play level when root privileges are needed for all tasks.

---

## License

This project is intended for educational and demonstration purposes.

It is not licensed for production use or commercial distribution.

---

## Future Improvements

The following enhancements are recommended to improve scalability, security, and maintainability:

* Add `terraform fmt`, `tflint`, and `checkov` as pre-commit / CI validation steps.
* Integrate `ansible-lint` to validate Ansible playbooks before deployment.
* Add `terraform-docs` for automatic module documentation generation.
* Introduce Terratest for end-to-end infrastructure testing.
* Refactor project into Terraform modules for better scalability and reuse.
* Support multi-environment deployments using Terraform workspaces (dev / staging / prod).
* Add an Application Load Balancer (ALB) with HTTPS termination.
* Replace single EC2 instance with Auto Scaling Group (ASG) for high availability.
* Add RDS read replica for improved database scalability and redundancy.
* Migrate from t2.micro to t3.micro for better performance and feature support.
* Remove SSH-based access entirely and enforce SSM-only architecture using VPC endpoints.

```

```
# Highly available AWS three-tier infrastructure

Terraform provisions two Availability Zones of EC2 web, application, and SQL Server infrastructure. The design follows [architecture-notes.md](architecture-notes.md). Implementation decisions and local verification results are recorded in [work-log.md](work-log.md).

## Architecture

```mermaid
flowchart TD
  client["Internet clients"] -->|HTTPS 443| edge["Public ALB · public subnets A + B"]
  edge -->|HTTP 8080| webA
  edge -->|HTTP 8080| webB
  webA -->|HTTP 80| internal["Internal ALB · private app subnets A + B"]
  webB -->|HTTP 80| internal
  internal -->|HTTP 8080| appA
  internal -->|HTTP 8080| appB
  subgraph A["Availability Zone A"]
    webA["Private web EC2"]
    appA["Private app EC2"]
    dbA["Private SQL EC2 + AZ-local data and log EBS"]
  end
  subgraph B["Availability Zone B"]
    webB["Private web EC2"]
    appB["Private app EC2"]
    dbB["Private SQL EC2 + AZ-local data and log EBS"]
  end
  appA -->|TCP 1433| listener["AG listener · configured after provisioning"]
  appB -->|TCP 1433| listener
  listener -->|Active primary| dbA
  listener -->|Active primary| dbB
  dbA <-->|WSFC and SQL replication| dbB
  appA -->|SMB| fsx["Multi-AZ FSx · application share and separate quorum share"]
  appB -->|SMB| fsx
  dbA -->|SMB witness| fsx
  dbB -->|SMB witness| fsx
  fsx --> ad["Managed Microsoft AD · two app subnets"]
```

Each AZ has a public subnet and dedicated private web, app, and DB subnets. The public subnets host internet-facing ALB nodes and one NAT gateway per AZ. Every private subnet uses the NAT in its own AZ for outbound connectivity. EC2 instances have private addresses only and use IMDSv2. Both ASGs start with two instances, span both zones, and use ALB health checks on `/health`. They replace unhealthy instances and support a rolling launch template refresh. Workload-driven scaling policies are an open sizing decision.

### Access, updates, and storage

| Source | Destination | Access |
| --- | --- | --- |
| Internet | Public ALB | TCP 443, TLS terminates at the ALB |
| Public ALB | Web EC2 | TCP 8080 |
| Web EC2 | Internal ALB | TCP 80 |
| Internal ALB | App EC2 | TCP 8080 |
| App EC2 | SQL listener on the DB nodes | TCP 1433 |
| App EC2 | FSx | TCP 445 for the application SMB share |
| SQL EC2 | FSx | TCP 445 for the quorum witness |
| SQL peer nodes | Each other | TCP 5022 for mirroring, TCP/UDP 3343 for WSFC, TCP 135 and 49152–65535 for RPC, TCP 445 and ICMP |

The security groups enforce the inbound sources shown above. SQL Server's security group applies to the node ENIs, so application hosts can also reach port 1433 on the nodes if SQL binds there. Configure application connections to use the listener FQDN and use SQL authentication and Windows Firewall policy to enforce the intended access. Private groups allow outbound IPv4. Web updates and all EC2 Systems Manager traffic use same-AZ NAT to reach HTTPS repositories and regional SSM endpoints. App and DB hosts use the same NAT path for Windows or SQL updates and VPC-local routes for AD, DNS, FSx, and cluster traffic. Use Session Manager or Run Command with authorized operator IAM permissions. For GUI work, use an approved SSM port-forwarding or Fleet Manager workflow with the corresponding IAM permissions and local Windows services. No inbound SSH, WinRM, or RDP is configured on EC2.

Point Windows app and SQL hosts at both directory DNS IPs from the Terraform output and verify DNS forwarding for AWS and external names. Managed AD provides an AWS-managed directory security group with rules for the VPC CIDR. Verify DNS (TCP/UDP 53), Kerberos (TCP/UDP 88 and 464), LDAP (TCP/UDP 389, TCP 636 if used), NTP (UDP 123), SMB (TCP 445), RPC (TCP 135 and 49152–65535), Global Catalog (TCP 3268/3269), and FSx to AD Web Services (TCP 9389). Mirror the required direction and scope in Windows Firewall and any customized NACL or directory SG. [AWS guidance for FSx and Managed AD](https://docs.aws.amazon.com/fsx/latest/WindowsGuide/fsx-aws-managed-ad.html)

SQL nodes have encrypted gp3 root disks and separate encrypted gp3 data and log volumes in their own AZ. Standalone data and log volumes survive routine EC2 termination and have Terraform `prevent_destroy` on the volume resource. Keep that declaration in state management. Define and test EBS snapshots and native SQL backups separately. Enable regional EBS encryption by default for web and app AMI-derived boot disks. Treat the ASG instances and their boot disks as disposable.

FSx uses `MULTI_AZ_1`, encryption at rest with the service default KMS key, seven days of automatic backups, and a final backup at deletion. It joins the Managed Microsoft AD directory created by Terraform. Create separate application and witness SMB shares. For commissioning, authorize TCP 5985 from a dedicated domain-joined management host security group to FSx and use the FSx remote administration endpoint with a delegated administrator. Application instances have SMB access only. Set share and NTFS permissions for the app service identity and the WSFC cluster computer identity respectively. Connect by DNS name using SMB 3 and verify Kerberos and SMB encryption. Keep SQL database files on the node-local volumes. [AWS guidance for FSx administration](https://docs.aws.amazon.com/fsx/latest/WindowsGuide/administering-file-systems.html)

## Prerequisites

- A deployment AWS account, two available AZs in the same Region, an unused IPv4 CIDR, and enough VPC, NAT, EIP, EC2, ALB, Directory Service and FSx quota. Confirm service availability, AMI architecture, instance sizes and costs.
- A regional issued ACM certificate for the public hostname and permission to point that hostname to the public ALB.
- Workload AMIs with a functioning SSM Agent, OS patch sources, and health handlers. Web and app services must start on TCP 8080 and return HTTP 200 at `/health`. Have web instances load the internal ALB URL from workload configuration at startup, including on ASG replacement. After provisioning, publish `http://<app_load_balancer_dns>` from the Terraform output to your configuration source, such as a Systems Manager Parameter Store parameter read by the web bootstrap. Grant the web role access to that parameter if using this approach. Keep the app configuration for SMB and SQL external to the image as well. Automate DNS, domain join and service identity configuration for every replacement Windows app instance using your approved image bootstrap or Systems Manager configuration. Those workload integrations are outside the Terraform modules.
- A patched, compatible Windows SQL Server AMI for both replicas, with the approved SQL edition and licensing. Use a supported Enterprise edition for a full AG. A plain Windows AMI requires installing SQL manually. Keep application and join credentials in a secret store and separately authorize retrieval by the processes that require them.
- Terraform 1.14.3 and access to the public Terraform provider registry for local checks. Commit the dependency lock file with the configuration.

## Bootstrap AWS state and IAM

Perform bootstrap once outside this stack with an authorized administrator.

1. Create a dedicated S3 bucket in the deployment Region with Block Public Access, bucket owner enforced, versioning and default SSE-S3 encryption. Require TLS in the bucket policy. Restrict access and save an approved state recovery procedure. Use one key such as `production/terraform.tfstate`; the backend enables native locking at `production/terraform.tfstate.tflock`.
2. Create or reuse the IAM OIDC provider for `https://token.actions.githubusercontent.com` with audience `sts.amazonaws.com`. Create distinct plan and apply IAM roles with `sts:AssumeRoleWithWebIdentity` trust. Restrict the plan role to the exact subject for this repository and `refs/heads/main`, and the apply role to the exact subject for this repository and environment `production`. For legacy subjects these are `repo:OWNER/REPO:ref:refs/heads/main` and `repo:OWNER/REPO:environment:production`. Use exact immutable subject values with owner and repository IDs if enabled by GitHub for the repository. Both roles must check the audience. [GitHub AWS OIDC setup and subject formats](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws)
3. Grant both roles scoped `s3:ListBucket` for the state path, `s3:GetObject` on the state key, and `s3:GetObject`, `s3:PutObject`, and `s3:DeleteObject` on the lock object. Grant only the apply role `s3:PutObject` on state. If substituting SSE-KMS, configure the backend key and grant the appropriate KMS key permissions for state reads and lock/state writes. [Terraform S3 backend permissions](https://developer.hashicorp.com/terraform/language/backend/s3)
4. Grant the plan role resource discovery and refresh permissions for EC2/VPC/EBS, ELBv2, EC2 Auto Scaling, IAM instance roles and profiles, Directory Service, FSx and resource tags. Grant the apply role those reads plus resource and tag lifecycle actions for those services. Scope writes by stack names, tags, Region and IAM resources where the service supports those conditions. Include Directory Service permissions for Managed AD and FSx permissions for final backups. Precreate required service-linked roles where supported or constrain `iam:CreateServiceLinkedRole` to the applicable service names. Restrict `iam:PassRole` to the stack's `<name>-ssm-*` role for EC2. Restrict which policies the apply role can attach to that role, or enforce an appropriate permissions boundary. The bootstrap roles, OIDC provider and bucket are outside this stack's state.

## GitHub approval and deployment

**Required reviewers was unavailable in this private repository during the Run 1 review.** The approval gate remains unverified here. Keep the apply role unconfigured until the repository supports Required reviewers and the `production` environment is configured. The apply job checks the environment through the GitHub API and exits before AWS authentication if the reviewer rule is missing, empty, unreadable, or allows self-review. [GitHub environment protections](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)

Use the following procedure after the prerequisite is met.

1. Protect `main` with required review and the Terraform validation status check. Restrict who can modify workflows. Set up a `production` GitHub environment before dispatching any run. Add required reviewers, enable **Prevent self-review**, disable administrator bypass, and allow deployments only from `main`. Confirm your GitHub plan supports required reviewers for the repository's visibility. [GitHub environment protections](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)
2. Add repository Actions variables `AWS_REGION`, `TF_STATE_BUCKET`, `TF_STATE_KEY`, `AWS_PLAN_ROLE_ARN` and `TF_CONFIG_JSON`. Set `AWS_APPLY_ROLE_ARN` as a `production` environment variable. Put the non-secret inputs shown in [terraform.tfvars.example](infra/terraform.tfvars.example) in `TF_CONFIG_JSON` as a JSON object with real environment values. Set repository Actions secrets `TF_DIRECTORY_PASSWORD` and `TF_PLAN_KEY`. Use a high-entropy random passphrase for `TF_PLAN_KEY` and share it with authorized reviewers through a secret manager.
3. Merge reviewed Terraform changes. Dispatch **Terraform deployment** from `main` with `deploy`. The OIDC plan job creates the binary plan and its human-readable rendering, encrypts the bundle, and publishes it as a one-day artifact. With the reviewer rule configured, the apply job waits in the protected environment and consumes the same run's artifact using the same commit and locked provider. If the plan expires, becomes stale, or apply fails, inspect current state and start a new run for review.
4. Review the run and commit before approval. Download and unzip the artifact on an authorized workstation. In a private working directory, use OpenSSL 3 and let it prompt for the passphrase.

   ```bash
   umask 077
   openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 \
     -in terraform-plan.tar.enc -out terraform-plan.tar
   tar -xf terraform-plan.tar
   shasum -a 256 -c plan.sha256
   ```

   Compare `commit.txt` with the workflow run SHA and inspect `plan-review.txt` for account, topology, IAM and any deletions or replacements. If the review passes, approve **production** in that run. The saved plan can include plaintext sensitive inputs such as the directory password once decrypted. Treat the plan, its text rendering, and state as sensitive. Keep them out of Git, issue comments, chat and logs. Remove decrypted local copies when the review is complete. [Terraform saved plan sensitivity](https://developer.hashicorp.com/terraform/cli/commands/plan)
5. After the workflow completes, obtain the Terraform outputs with authorized state access. Point public DNS at the web ALB and configure the web service with the internal ALB DNS. Finish the app, storage and SQL setup below before routing production traffic.

## SQL Server Always On commissioning

Terraform provisions two Windows EC2 nodes, SSM access, SQL and WSFC security group rules, AZ-local disks and three IP addresses on each node ENI. The `sql_nodes` output identifies the node IP, WSFC cluster IP, AG listener IP, and volumes per AZ. Terraform leaves guest configuration, SQL, WSFC and application integration to the deployment team.

1. Configure both nodes with directory DNS and correct time. Rename hosts, domain-join, verify DC discovery and create approved SQL service identities. Grant the delegations for creating the cluster name object and availability group listener virtual computer object in the correct OU, or prestage the objects and delegate permissions. Verify dynamic DNS permissions, SQL service SPNs for Kerberos if used, and secure listener TLS certificate trust.
2. Identify the new EBS disks by volume ID before initializing them. Format and assign consistent mount points or drive letters on both nodes. Set the SQL data and log paths to the matching EBS volumes. Install or verify matching SQL builds and set the fixed client port to 1433. Synchronize required server-level logins, jobs, certificates and other dependencies.
3. Install the Failover Clustering feature on both nodes. Run full cluster validation, resolve failures and document the result. Create a multi-subnet WSFC with no shared disks using the reserved cluster IP for each subnet. Confirm the cluster name resolves and is online. Enable a file share witness on the separate FSx share and grant the cluster computer account access. Verify node votes, witness status and quorum behavior when either node is unavailable.
4. Enable Always On on both instances and restart SQL services. Configure and grant access to the database mirroring endpoints on TCP 5022. Put each database in full recovery mode and take the required backups. Create the AG, seed each secondary via the approved backup/restore or automatic seeding method, and configure synchronous commit and automatic failover on both eligible replicas. Confirm every database is synchronized before testing.
5. Create the listener on TCP 1433 with one static listener IP per DB subnet, using the reserved addresses and the appropriate subnet masks. Verify the cluster brings the correct IP online in each AZ and registers the intended DNS records. For compatible clients, use `RegisterAllProvidersIP=1` and `MultiSubnetFailover=True`, confirm the listener FQDN matches the SQL TLS certificate, and configure retry and connection-pool recovery. Validate any legacy driver strategy separately. [AWS guidance for configuring and testing SQL Server clustering](https://docs.aws.amazon.com/sql-server-ec2/latest/userguide/create-sql-server-on-ec2-instance.html)

## Verification checklist

- [ ] Verify eight subnets across two AZs, with only the public pair routed directly to the internet gateway. Verify both NAT routes are AZ-local and all web, app and DB EC2 instances have only private addresses.
- [ ] Verify both ALBs use the intended subnet pairs and have healthy targets in both AZs. Test public HTTPS, web to internal ALB to app, and app to SQL listener. Test that the internet cannot directly reach instances, web cannot reach SQL or SMB, and unintended sources cannot reach either private target tier.
- [ ] Verify SSM connectivity and OS update sources for all three tiers. Verify Windows domain join, DNS, time sync and intended Windows Firewall rules. Replace one app instance and confirm it rejoins the domain and restores service automatically.
- [ ] Verify EBS encryption, volume placement, attachment, size and guest drive mappings. Verify snapshot and native SQL backup restore. Verify FSx Multi-AZ status, encryption, backups, DNS resolution and Kerberos SMB access from both app AZs. Confirm the witness share grants only the intended access and test SMB recovery during a controlled FSx failover.
- [ ] Save the successful WSFC validation report. Confirm the witness is online, the cluster maintains quorum with either node down, the endpoints connect, and both replicas report healthy and synchronized in AG DMVs.
- [ ] Through the listener, write a uniquely identified transaction and confirm replication on a readable secondary or by reading the same data after planned failover. Record synchronization status and log send and redo queues.
- [ ] From an app instance in each AZ, run a continuous listener-based read/write test during a planned failover and failback. Verify the role and active IP move, DNS resolves as intended, committed data remains, and client retries and pooled connections recover within the agreed RTO.
- [ ] In a controlled test with synchronized replicas and healthy quorum, simulate loss of the primary node or AZ. Verify automatic promotion, listener connectivity, resumed application writes, and recovery of the old primary as a synchronized secondary. Record outage duration and observed data loss against RTO/RPO. Treat replication and failover as operational only after these checks pass.

## Teardown

1. Stop application writes and dependent traffic. Preserve tested SQL backups, required EBS snapshots and any necessary FSx backups. Remove workload integrations, cluster dependencies, and public DNS routing as appropriate.
2. To delete the SQL data and log volumes, review a code change that explicitly removes their `prevent_destroy` guard. For retention, have an authorized state operator remove the corresponding attachments and volumes from Terraform management using reviewed `removed` blocks with `destroy = false`, after safely detaching or planning for instance termination. Verify their ownership, retention and recovery procedure before destroying the stack.
3. Once Required reviewers is available and configured, dispatch the workflow with `destroy` and review and approve that saved plan in the same protected environment. Confirm FSx’s final backup and any retained volumes after completion. Keep the versioned backend and retained backups through the approved recovery period. Retire state and the bootstrap resources separately once their retention and access requirements are satisfied.

## Local validation

```bash
(cd infra && terraform fmt -check -recursive &&
  terraform init -backend=false -input=false -lockfile=readonly && terraform validate)
actionlint .github/workflows/deploy.yml .github/workflows/validate.yml
```

These commands run without AWS credentials. The work log records local results. The live checklist and the GitHub OIDC and approval flow require a configured AWS and GitHub environment.

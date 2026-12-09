Architecture notes
Goal and source
Build a reviewable Terraform repository and GitHub Actions workflows for a highly available, three-tier AWS environment spanning exactly two distinct Availability Zones in one Region. Use EC2 for the web, application, and SQL Server tiers. Review the saved Terraform plan before approving deployment or teardown.

These notes were assembled from the original capstone brief and the Run 1 review for use in Run 2. Run 1 used the prompt because this file was absent. Contact-centre analytics notes are intentionally excluded because they do not apply to this infrastructure. Use placeholder values for account-specific inputs.
Network and compute
- Create one VPC with eight subnets. In each AZ, provide one public subnet and separate private web, application, and database subnets. Validate the input requires two distinct AZs.
- Place the internet-facing Application Load Balancer in the public subnets and the internal Application Load Balancer in the private application subnets. Web and application Auto Scaling groups each span their corresponding private subnet pair. Keep all EC2 instances on private IPs.
- Use same-AZ NAT for private outbound internet access and document the access needed for instance updates and Systems Manager. Enable VPC DNS and document the directory DNS configuration required by Windows hosts.
Source	Destination	Traffic
Internet	Public ALB	HTTPS 443
Public ALB	Web EC2	HTTP 8080
Web EC2	Internal ALB	HTTP 80
Internal ALB	App EC2	HTTP 8080
App EC2	SQL listener	TCP 1433
App EC2	FSx application share	SMB TCP 445
SQL EC2	FSx quorum share	SMB TCP 445 if using the file share witness


Use security-group references for tier-to-tier ingress. Document AD, clustering, replication, and management ports and their intended sources. Confirm whether the app tier needs FSx administration access on TCP 5985 before retaining that rule. Document AMI and startup prerequisites, including target health checks at /health returning HTTP 200 on port 8080 and how the web tier receives the internal ALB address.
SQL Server and storage
- Provision one Windows EC2 instance for SQL Server in each database subnet. Use encrypted EBS root disks and separate encrypted data and log volumes for each node, created and attached in the same AZ. Document Terraform deletion protection, backup and restore expectations, and how to retain or deliberately remove the volumes during teardown.
- Provision encrypted Multi-AZ Amazon FSx for Windows File Server with backup retention. Document the Managed Microsoft AD integration, DNS, and permissions for the application SMB share and a separate witness share if selected. SQL data and log files reside on the node-local EBS volumes.
- Prepare the networking, IP assignments, security groups, and disks for a multi-subnet SQL Server Always On Availability Group. Document the remaining work for domain join, Windows disk setup, WSFC validation and quorum, SQL build and endpoint setup, replica seeding and synchronization, listener configuration, and application connection settings.
- Treat replication and failover as verified only after live tests confirm synchronization, committed data after failover, planned failover and failback, automatic failover under a controlled failure, and application reconnection through the listener. Record recovery time and observed data loss against agreed targets.
Deployment workflow
- Place the root configuration and example variable file in infra/. Use infra/modules/compute, infra/modules/security, infra/modules/networking, infra/modules/database, and infra/modules/storage. Place GitHub Actions YAML in .github/workflows/. Keep the README and work log at the repository root.
- Pull requests run terraform fmt -check -recursive, terraform init -backend=false, and terraform validate without AWS credentials.
- A manually triggered workflow uses GitHub OIDC with distinct plan and apply roles. It generates a saved plan and readable review output, protects the artifact, and makes it available for review before approval. The apply job uses the same commit and the exact saved plan from the same run after a required review through the production environment. Verify artifact integrity and document reviewer access to the encrypted review output.
- Use an encrypted S3 backend with state locking. Document backend and IAM bootstrap, GitHub environment configuration, and handling of sensitive plan and state files. Keep secrets out of source control and logs.
- The current private repository did not expose Required reviewers during Run 1 review. Record the approval gate as unverified there. Keep the real deployment workflow unrun during the capstone validation.
Run 2 acceptance criteria
- Read this file and inspect the existing implementation. Record files inspected, deviations, decisions, uncertainties, and actual check results in work-log.md.
- Review the workflow summary fix and run actionlint for both workflows if available. Run local Terraform checks with placeholder values. Record any checks that could not run and why.
- Ensure the README includes an architecture diagram, prerequisites, bootstrap and deployment instructions, teardown instructions, and a live verification checklist for subnet placement, target health, tier-to-tier access, storage, and SQL Server readiness.
- Do not use AWS credentials, run a live AWS plan or Terraform apply, or change AWS resources. Report what was verified locally and what still requires a configured GitHub or AWS environment.
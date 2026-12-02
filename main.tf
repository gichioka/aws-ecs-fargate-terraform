terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }

    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

# ============================================================
# Provider
# ============================================================

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

# ============================================================
# Variables
# ============================================================

variable "project" {
  default = "myapp"
}

variable "environment" {
  default = "production"
}

variable "aws_region" {
  default = "ap-northeast-1"
}

variable "vpc_cidr" {
  default = "10.0.0.0/16"
}

variable "az_count" {
  default = 2
}

variable "container_port" {
  description = "Laravel application port"
  default     = 8000
}

variable "app_cpu" {
  default = "512"
}

variable "app_memory" {
  default = "1024"
}

variable "app_desired_count" {
  default = 1
}

variable "db_name" {
  default = "myapp_db"
}

variable "db_master_username" {
  default = "admin"
}

# ============================================================
# Availability Zones
# ============================================================

data "aws_availability_zones" "available" {
  state = "available"
}

# ============================================================
# Existing ECR
# ============================================================

data "aws_ecr_repository" "app" {
  name = "myapp-app"
}

locals {
  container_image = "${data.aws_ecr_repository.app.repository_url}:latest"
}

# ============================================================
# VPC
# ============================================================

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.project}-vpc"
  }
}

# ============================================================
# Internet Gateway
# ============================================================

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project}-igw"
  }
}

# ============================================================
# Public Subnets
# ============================================================

resource "aws_subnet" "public" {
  count = var.az_count

  vpc_id = aws_vpc.main.id

  cidr_block = cidrsubnet(
    var.vpc_cidr,
    8,
    count.index
  )

  availability_zone = data.aws_availability_zones.available.names[count.index]

  map_public_ip_on_launch = true

  tags = {
    Name = "${var.project}-public-${count.index}"
  }
}

# ============================================================
# Private App Subnets
# ============================================================

resource "aws_subnet" "private_app" {
  count = var.az_count

  vpc_id = aws_vpc.main.id

  cidr_block = cidrsubnet(
    var.vpc_cidr,
    8,
    count.index + 10
  )

  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = {
    Name = "${var.project}-private-app-${count.index}"
  }
}

# ============================================================
# Private DB Subnets
# ============================================================

resource "aws_subnet" "private_db" {
  count = var.az_count

  vpc_id = aws_vpc.main.id

  cidr_block = cidrsubnet(
    var.vpc_cidr,
    8,
    count.index + 20
  )

  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = {
    Name = "${var.project}-private-db-${count.index}"
  }
}

# ============================================================
# NAT Gateway
# ============================================================

resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "${var.project}-nat-eip"
  }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  depends_on = [
    aws_internet_gateway.main
  ]

  tags = {
    Name = "${var.project}-nat"
  }
}

# ============================================================
# Public Route Table
# ============================================================

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${var.project}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count = var.az_count

  subnet_id = aws_subnet.public[count.index].id

  route_table_id = aws_route_table.public.id
}

# ============================================================
# Private Route Tables
# ============================================================

resource "aws_route_table" "private" {
  count = var.az_count

  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = {
    Name = "${var.project}-private-rt-${count.index}"
  }
}

resource "aws_route_table_association" "private_app" {
  count = var.az_count

  subnet_id = aws_subnet.private_app[count.index].id

  route_table_id = aws_route_table.private[count.index].id
}

resource "aws_route_table_association" "private_db" {
  count = var.az_count

  subnet_id = aws_subnet.private_db[count.index].id

  route_table_id = aws_route_table.private[count.index].id
}

# ============================================================
# Security Group - ALB
# ============================================================

resource "aws_security_group" "alb" {
  name_prefix = "${var.project}-alb-"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project}-alb-sg"
  }
}

# ============================================================
# Security Group - ECS
# ============================================================

resource "aws_security_group" "ecs" {
  name_prefix = "${var.project}-ecs-"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project}-ecs-sg"
  }
}

# ============================================================
# Security Group - ECS Exec VPC Endpoints
# ============================================================

resource "aws_security_group" "vpce" {
  name_prefix = "${var.project}-vpce-"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "HTTPS from ECS tasks"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project}-vpce-sg"
  }
}

# ============================================================
# ECS Exec VPC Endpoints
#
# SSM
# SSMMessages
# EC2Messages
# ============================================================

resource "aws_vpc_endpoint" "ssm" {
  vpc_id = aws_vpc.main.id

  service_name = "com.amazonaws.${var.aws_region}.ssm"

  vpc_endpoint_type = "Interface"

  subnet_ids = aws_subnet.private_app[*].id

  security_group_ids = [
    aws_security_group.vpce.id
  ]

  private_dns_enabled = true

  tags = {
    Name = "${var.project}-ssm-endpoint"
  }
}

resource "aws_vpc_endpoint" "ssmmessages" {
  vpc_id = aws_vpc.main.id

  service_name = "com.amazonaws.${var.aws_region}.ssmmessages"

  vpc_endpoint_type = "Interface"

  subnet_ids = aws_subnet.private_app[*].id

  security_group_ids = [
    aws_security_group.vpce.id
  ]

  private_dns_enabled = true

  tags = {
    Name = "${var.project}-ssmmessages-endpoint"
  }
}

resource "aws_vpc_endpoint" "ec2messages" {
  vpc_id = aws_vpc.main.id

  service_name = "com.amazonaws.${var.aws_region}.ec2messages"

  vpc_endpoint_type = "Interface"

  subnet_ids = aws_subnet.private_app[*].id

  security_group_ids = [
    aws_security_group.vpce.id
  ]

  private_dns_enabled = true

  tags = {
    Name = "${var.project}-ec2messages-endpoint"
  }
}

# ============================================================
# Security Group - Aurora
# ============================================================

resource "aws_security_group" "aurora" {
  name_prefix = "${var.project}-aurora-"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project}-aurora-sg"
  }
}

# ============================================================
# Aurora DB Subnet Group
# ============================================================

resource "aws_db_subnet_group" "aurora" {
  name = "${var.project}-aurora-subnet-group"

  subnet_ids = aws_subnet.private_db[*].id

  tags = {
    Name = "${var.project}-aurora-subnet-group"
  }
}

# ============================================================
# Aurora MySQL Serverless v2
# ============================================================

resource "aws_rds_cluster" "aurora" {
  cluster_identifier = "${var.project}-aurora"

  engine      = "aurora-mysql"
  engine_mode = "provisioned"

  engine_version = "8.0.mysql_aurora.3.08.0"

  database_name = var.db_name

  master_username = var.db_master_username

  db_subnet_group_name = aws_db_subnet_group.aurora.name
  
  skip_final_snapshot = true

  vpc_security_group_ids = [
    aws_security_group.aurora.id
  ]

  manage_master_user_password = true

  backup_retention_period = 7

  storage_encrypted = true

  serverlessv2_scaling_configuration {
    min_capacity = 0.5
    max_capacity = 4
  }

  tags = {
    Name = "${var.project}-aurora"
  }
}

# ============================================================
# Aurora Instance
# ============================================================

resource "aws_rds_cluster_instance" "aurora" {
  count = 1

  identifier = "${var.project}-aurora-${count.index}"

  cluster_identifier = aws_rds_cluster.aurora.id

  instance_class = "db.serverless"

  engine = aws_rds_cluster.aurora.engine

  engine_version = aws_rds_cluster.aurora.engine_version

  tags = {
    Name = "${var.project}-aurora-${count.index}"
  }
}

# ============================================================
# Aurora Secret
# ============================================================

locals {
  db_secret_arn = aws_rds_cluster.aurora.master_user_secret[0].secret_arn
}

# ============================================================
# Laravel APP_KEY
# ============================================================

resource "random_id" "app_key" {
  byte_length = 32
}

resource "aws_secretsmanager_secret" "app_key" {
  name = "${var.project}/${var.environment}/app-key"

  tags = {
    Name = "${var.project}-app-key"
  }
}

resource "aws_secretsmanager_secret_version" "app_key" {
  secret_id = aws_secretsmanager_secret.app_key.id

  secret_string = "base64:${random_id.app_key.b64_std}"

  lifecycle {
    ignore_changes = [
      secret_string
    ]
  }
}

# ============================================================
# CloudWatch Logs
# ============================================================

resource "aws_cloudwatch_log_group" "app" {
  name = "/ecs/${var.project}/app"

  retention_in_days = 30

  tags = {
    Name = "${var.project}-app-logs"
  }
}

# ============================================================
# IAM Assume Role
# ============================================================

data "aws_iam_policy_document" "ecs_assume" {
  statement {
    actions = [
      "sts:AssumeRole"
    ]

    principals {
      type = "Service"

      identifiers = [
        "ecs-tasks.amazonaws.com"
      ]
    }
  }
}

# ============================================================
# ECS Task Execution Role
# ============================================================

resource "aws_iam_role" "ecs_task_execution" {
  name = "${var.project}-ecs-task-execution"

  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution" {
  role = aws_iam_role.ecs_task_execution.name

  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# ============================================================
# Secrets Manager Access
# ============================================================

resource "aws_iam_role_policy" "ecs_task_execution_secrets" {
  name = "${var.project}-secrets-access"

  role = aws_iam_role.ecs_task_execution.id

  policy = jsonencode({
    Version = "2012-10-17"

    Statement = [
      {
        Effect = "Allow"

        Action = [
          "secretsmanager:GetSecretValue"
        ]

        Resource = [
          local.db_secret_arn,
          aws_secretsmanager_secret.app_key.arn
        ]
      }
    ]
  })
}

# ============================================================
# ECS Task Role
# ============================================================

resource "aws_iam_role" "ecs_task" {
  name = "${var.project}-ecs-task"

  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

# ============================================================
# ECS Exec IAM Policy
# ============================================================

resource "aws_iam_role_policy" "ecs_exec" {
  name = "${var.project}-ecs-exec"

  role = aws_iam_role.ecs_task.id

  policy = jsonencode({
    Version = "2012-10-17"

    Statement = [
      {
        Effect = "Allow"

        Action = [
          "ssm:UpdateInstanceInformation",
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel"
        ]

        Resource = "*"
      }
    ]
  })
}

# ============================================================
# ECS Cluster
# ============================================================

resource "aws_ecs_cluster" "main" {
  name = "${var.project}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = {
    Name = "${var.project}-cluster"
  }
}

# ============================================================
# ECS Task Definition
# ============================================================

resource "aws_ecs_task_definition" "app" {
  family = "${var.project}-app"

  requires_compatibilities = [
    "FARGATE"
  ]

  network_mode = "awsvpc"

  cpu    = var.app_cpu
  memory = var.app_memory

  execution_role_arn = aws_iam_role.ecs_task_execution.arn

  task_role_arn = aws_iam_role.ecs_task.arn

  container_definitions = jsonencode([
    {
      name = "app"

      image = local.container_image

      essential = true

      portMappings = [
        {
          containerPort = 8000
          hostPort      = 8000
          protocol      = "tcp"
        }
      ]

      environment = [
        {
          name  = "APP_ENV"
          value = var.environment
        },
        {
          name  = "APP_DEBUG"
          value = "false"
        },
        {
          name  = "DB_CONNECTION"
          value = "mysql"
        },
        {
          name  = "DB_HOST"
          value = aws_rds_cluster.aurora.endpoint
        },
        {
          name  = "DB_PORT"
          value = "3306"
        },
        {
          name  = "DB_DATABASE"
          value = var.db_name
        },
        {
          name  = "DB_USERNAME"
          value = var.db_master_username
        }
      ]

      secrets = [
        {
          name      = "APP_KEY"
          valueFrom = aws_secretsmanager_secret.app_key.arn
        },
        {
          name      = "DB_PASSWORD"
          valueFrom = "${local.db_secret_arn}:password::"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"

        options = {
          awslogs-group         = aws_cloudwatch_log_group.app.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "app"
        }
      }
    }
  ])

  depends_on = [
    aws_iam_role_policy.ecs_exec,
    aws_iam_role_policy.ecs_task_execution_secrets
  ]

  tags = {
    Name = "${var.project}-task"
  }
}

# ============================================================
# Application Load Balancer
# ============================================================

resource "aws_lb" "main" {
  name = "${var.project}-alb"

  internal = false

  load_balancer_type = "application"

  security_groups = [
    aws_security_group.alb.id
  ]

  subnets = aws_subnet.public[*].id

  tags = {
    Name = "${var.project}-alb"
  }
}

# ============================================================
# ALB Target Group
# ============================================================

resource "aws_lb_target_group" "app" {
  name = "${var.project}-tg"

  port     = 8000
  protocol = "HTTP"

  vpc_id = aws_vpc.main.id

  target_type = "ip"

  health_check {
    path     = "/up"
    protocol = "HTTP"
    port     = "8000"

    healthy_threshold   = 2
    unhealthy_threshold = 3

    timeout  = 5
    interval = 15

    matcher = "200"
  }

  tags = {
    Name = "${var.project}-tg"
  }
}

# ============================================================
# ALB Listener
# ============================================================

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn

  port     = 80
  protocol = "HTTP"

  default_action {
    type = "forward"

    target_group_arn = aws_lb_target_group.app.arn
  }
}

# ============================================================
# ECS Service
# ============================================================

resource "aws_ecs_service" "app" {
  name = "${var.project}-service"

  cluster = aws_ecs_cluster.main.id

  task_definition = aws_ecs_task_definition.app.arn

  desired_count = var.app_desired_count

  launch_type = "FARGATE"

  # ==========================================================
  # ECS Exec
  # ==========================================================

  enable_execute_command = true

  network_configuration {
    subnets = aws_subnet.private_app[*].id

    security_groups = [
      aws_security_group.ecs.id
    ]

    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn

    container_name = "app"

    container_port = 8000
  }

  deployment_minimum_healthy_percent = 100

  deployment_maximum_percent = 200

  force_new_deployment = true

  depends_on = [
    aws_lb_listener.http,
    aws_iam_role_policy.ecs_exec,
    aws_vpc_endpoint.ssmmessages
  ]

  tags = {
    Name = "${var.project}-service"
  }
}

# ============================================================
# Outputs
# ============================================================

output "alb_dns_name" {
  value = aws_lb.main.dns_name
}

output "ecr_repository_url" {
  value = data.aws_ecr_repository.app.repository_url
}

output "container_image" {
  value = local.container_image
}

output "aurora_endpoint" {
  value = aws_rds_cluster.aurora.endpoint
}

output "aurora_reader_endpoint" {
  value = aws_rds_cluster.aurora.reader_endpoint
}

output "ecs_cluster_name" {
  value = aws_ecs_cluster.main.name
}

output "ecs_service_name" {
  value = aws_ecs_service.app.name
}

output "db_credentials_secret_arn" {
  value = local.db_secret_arn
}

output "ecs_exec_vpc_endpoint_ssm" {
  value = aws_vpc_endpoint.ssm.id
}

output "ecs_exec_vpc_endpoint_ssmmessages" {
  value = aws_vpc_endpoint.ssmmessages.id
}

output "ecs_exec_vpc_endpoint_ec2messages" {
  value = aws_vpc_endpoint.ec2messages.id
}
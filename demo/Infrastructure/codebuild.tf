# CodeBuild 是 AWS 提供的云端构建服务。
# 以前你在本机执行 docker build / docker push；以后这些命令会逐步搬到 CodeBuild 里执行。

# CodeBuild 运行时需要一个 IAM Role。
# 这段 policy 的作用是允许 CodeBuild 服务“扮演”下面这个 role。
data "aws_iam_policy_document" "codebuild_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
  }
}

# 创建 backend CodeBuild 使用的 IAM Role。
resource "aws_iam_role" "codebuild_backend" {
  name               = "demo-backend-codebuild-role-tf"
  assume_role_policy = data.aws_iam_policy_document.codebuild_assume_role.json
}

# 先给 CodeBuild 最基础的 CloudWatch Logs 权限和 ECR 权限。
# Logs 权限让我们能在 AWS Console 看到命令输出。
# ECR 权限让 CodeBuild 下一步可以登录 ECR，并把 Docker image push 到 ECR。
resource "aws_iam_role_policy" "codebuild_backend_logs" {
  name = "demo-backend-codebuild-logs-policy-tf"
  role = aws_iam_role.codebuild_backend.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # 第一组权限：允许 CodeBuild 写 CloudWatch Logs。
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "*"
      },
      # 第二组权限：允许 CodeBuild 获取 ECR 登录 token。
      # 因为 ECR 是私有镜像仓库，不是任何机器都能直接 push image。
      # CodeBuild 要把 Docker image 推到 ECR，第一步必须先“登录”ECR。
      # ecr:GetAuthorizationToken 就是让 CodeBuild 向 ECR 要一个临时登录凭证。
      # 拿到 token 后，buildspec 里才能执行类似 aws ecr get-login-password | docker login ...。
      # 没有这个权限，后面 docker push 会因为未登录而失败。

      # 这个权限必须是 Resource = "*"，AWS ECR 的登录 token 不是某一个 repository 专属资源。
      {
        Effect = "Allow"
        Action = [
          "ecr:GetAuthorizationToken"
        ]
        Resource = "*"
      },
      # 第三组权限：允许 CodeBuild 把 backend image layer 和 image manifest push 到 backend ECR。

      # 第二组权限只解决“能不能登录 ECR”。
      # 登录成功以后，CodeBuild 还要真正上传 image 内容。
      # 第三组权限就是允许它上传 image 的各个部分：检查 layer、开始上传 layer、上传 layer 分片、完成上传、最后写入 image manifest。
      # 你可以理解成：第二组是“拿门禁卡进仓库”，第三组是“允许把货物放进指定货架”。
      # 所以只给第二组，docker login 会成功，但 docker push 还是会失败。
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:CompleteLayerUpload",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart"
        ]
        Resource = aws_ecr_repository.backend.arn
      }
    ]
  })
}

# 创建 backend 的 CodeBuild Project。
# 这个 Project 就是 AWS Console 里可以手动点击 Start build 的构建任务。
resource "aws_codebuild_project" "backend" {
  name          = "demo-backend-build-tf"
  description   = "Run the backend buildspec for the demo project."
  service_role  = aws_iam_role.codebuild_backend.arn
  build_timeout = 10

  # 现在还没有接 GitHub 或 CodePipeline，所以先用 NO_SOURCE。
  # 这表示 CodeBuild 不会自己去拉代码，只运行我们直接传给它的 buildspec 内容。
  source {
    type      = "NO_SOURCE"
    buildspec = file("${path.module}/buildspec-backend.yml")
  }

  # 现在只是验证 buildspec 能执行，不需要生成任何构建产物。
  artifacts {
    type = "NO_ARTIFACTS"
  }

  # CodeBuild 会启动一个临时 Linux container，在里面执行 buildspec 的 commands。
  environment {
    # compute_type 表示构建机器规格；SMALL 对当前 demo 足够。
    compute_type = "BUILD_GENERAL1_SMALL"

    # image 表示 CodeBuild 使用哪一个官方构建镜像。
    image = "aws/codebuild/standard:7.0"

    # type 表示这是普通 Linux container 构建环境。
    type = "LINUX_CONTAINER"

    # privileged_mode 允许 CodeBuild 在构建环境里运行 Docker daemon。
    # 后面 buildspec 要执行 docker build，所以这里必须打开。
    privileged_mode = true

    # 给 buildspec 提供 AWS_ACCOUNT_ID 变量。
    environment_variable {
      # 变量名；buildspec 里会用 $AWS_ACCOUNT_ID 读取它。
      name = "AWS_ACCOUNT_ID"

      # 当前 AWS account id，用来拼出 ECR registry 地址。
      value = data.aws_caller_identity.current.account_id
    }

    # 给 buildspec 提供 backend ECR repository 的完整地址。
    environment_variable {
      # 变量名；buildspec 里会用 $REPOSITORY_URI 读取它。
      name = "REPOSITORY_URI"

      # 当前 Terraform 创建的 backend ECR repository URL。
      value = aws_ecr_repository.backend.repository_url
    }
  }
}

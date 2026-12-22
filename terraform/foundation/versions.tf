terraform {
  required_version = "~> 1.17"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # Bucket and region are passed in by scripts/tf.sh.
  backend "s3" {
    key          = "foundation.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = { Project = "storeops", Environment = "shared", ManagedBy = "terraform" }
  }
}

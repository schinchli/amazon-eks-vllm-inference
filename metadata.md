# Publishing metadata

**Title:** We load-tested an inference-ready Amazon EKS cluster. GPU memory was not the limit.

**Subtitle:** How a 320-request benchmark on g5.2xlarge hit max_num_seqs = 256 at 43% KV cache, plus the awslabs/ai-on-eks gotchas to fix before production.

**SEO title:** Deploying real-time LLM inference with vLLM on an inference-ready Amazon EKS cluster

## Alternative titles

1. **Pain point:** 256 Running, 64 Queued, KV Cache Half Empty: Sizing vLLM on Amazon EKS
2. **Curiosity:** What One 24 GB GPU Can Really Serve: vLLM on Amazon EKS, Measured
3. **Stack-specific SEO:** Deploy vLLM on Amazon EKS with ai-on-eks, Karpenter GPU NodePools, and Terraform
4. **Cost and scale:** From Pending Pod to First Token in Six Minutes: GPU Autoscaling with Karpenter
5. **Multi-node scaling:** From Qwen 3 to Trillion-Parameter Models on One Amazon EKS Blueprint

## Medium tags

`AWS`, `Amazon EKS`, `Kubernetes`, `Generative AI`, `Terraform`

## SEO meta description

Deploy Qwen 3 with vLLM on Amazon EKS using Terraform and Karpenter. Includes measured GPU memory, KV cache sizing, and the metrics to watch.

## Closing question

Are you standardizing on NVIDIA GPUs (`g5`/`g6e`/`p5`) or AWS Neuron (`inf2`/`trn1`) for self-hosted inference in 2027?

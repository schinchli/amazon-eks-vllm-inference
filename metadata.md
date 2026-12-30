# Publishing metadata

**Title:** My GPU had memory to spare. vLLM still made 64 requests wait.

**Subtitle:** I sent 320 concurrent requests to one g5.2xlarge on Amazon EKS, and a queue formed with the KV cache only 43% full. Here's the limit I hit, the math that predicts it, and the gotchas to fix before production.

**SEO title:** Why vLLM on Amazon EKS queues requests at 43% KV cache

## Alternative titles

1. **Pain point:** We load-tested an inference-ready Amazon EKS cluster. GPU memory was not the limit.
2. **Curiosity:** What One 24 GB GPU Can Really Serve: vLLM on Amazon EKS, Measured
3. **Stack-specific SEO:** Deploy vLLM on Amazon EKS with ai-on-eks, Karpenter GPU NodePools, and Terraform
4. **Cost and scale:** From Pending Pod to First Token in Six Minutes: GPU Autoscaling with Karpenter
5. **Multi-node scaling:** From Qwen 3 to Trillion-Parameter Models on One Amazon EKS Blueprint

## Medium tags

`AWS`, `Amazon EKS`, `Kubernetes`, `Generative AI`, `Terraform`

## SEO meta description

I load-tested vLLM on Amazon EKS. Requests queued at 43% KV cache. See the wall, the formula that predicts it, and the cost per million tokens.

## Closing question

Are you standardizing on NVIDIA GPUs (`g5`/`g6e`/`p5`) or AWS Neuron (`inf2`/`trn1`) for self-hosted inference in 2027?

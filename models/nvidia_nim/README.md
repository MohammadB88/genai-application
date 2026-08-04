# 🚀 Deploying NVIDIA NIM Models Anywhere

NVIDIA NIM provides prebuilt, optimized microservices for deploying AI models efficiently across diverse environments. Whether you're working on a local workstation, cloud infrastructure, or Kubernetes clusters, NIM ensures streamlined deployment and high-performance inference

## 📦 Prerequisites

- Kubernetes: At this point, OpenShift is preferred!
- NVIDIA GPU: Ensure access to an NVIDIA GPU with appropriate drivers installed.
- NGC API Key: Obtain an API key from the [NVIDIA NGC Catalog](https://ngc.nvidia.com/).
- NVIDIA Developer Program Membership: Join the [NVIDIA Developer Program](https://developer.nvidia.com/) for access to NIM microservices

## ☁️ Deploying on Kubernetes

For scalable deployments, use Kubernetes with the following steps:

### Create the Image Pull Secret:
Create an Image Pull Secret to pull NIM images from *"nvcr.io"* container registery:

```shell
oc create secret docker-registry nim-pull-secret --docker-username='$oauthtoken' --docker-server='nvcr.io' --docker-password='nvapi-XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX'
```

### Create the NGC API Key Secret:


### Create a PersistentVolumeClaim (PVC):

### Define the Deployment:

### Deploy all the resources, except *image pull secret*, in one shot!

On openshift create a Namespace called *"model-nividia-nim"* and deploy the resoruces from the file in this directory. 

***Attention:*** Remember to replace the *"API_KEY_GENERATED_FROM_NGC"* with the *"API_KEY"* generated on *"NVIDIA NGC"* website

### TODOs
- [x] a script to automate model deployment with nim from the dir -- see `env_preparation/models_deploy.sh`
- [x] in this script, secret creation for image-pulling and ngc-api will be also automated
- [ ]

## 🧩 Model-Free NIM

Unlike the per-model dirs above (`llama321b/`, `llama3-8b/`, ...), which pin a
model-specific image tag, [Model-Free NIM](https://docs.nvidia.com/nim/large-language-models/latest/deployment/model-free-nim.html)
uses one generic NIM-LLM image and points it at the model via the `NIM_MODEL_PATH` env
var. Two example deployments of `meta/llama-3.2-1b-instruct` are provided:

- [`model-free/ngc/`](model-free/ngc/) -- artifacts downloaded directly from the NGC
  catalog over the internet at container startup.
- [`model-free/s3/`](model-free/s3/) -- artifacts served from S3-compatible storage
  (in-cluster MinIO) instead; populated by first running `model-free/ngc/` once. Useful
  for restricted/air-gapped clusters that shouldn't reach NGC at model-serving time.

See [`model-free/README.md`](model-free/README.md) for exact deployment steps.

## 🪣 Model-Specific NIM from S3

[`llama321b-s3/`](llama321b-s3/) shows that `NIM_MODEL_PATH=s3://...` also works with a
pinned per-model image tag (not just the generic model-free image above) -- i.e. the
same S3-sourcing benefit as `model-free/s3/`, but keeping a model-specific deployment
like `llama321b/`. See [`llama321b-s3/README.md`](llama321b-s3/README.md).

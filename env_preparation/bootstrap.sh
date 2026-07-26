#!/bin/bash

# Clone example repositories for GenAI application and load testing
git clone https://github.com/MohammadB88/genai-application.git

# Navigate to the environment preparation directory
cd genai-application/env_preparation

# delete the existiing resources
./env_preparation/remove_resources_argocd.sh

# remove the existing namespaces
./env_preparation/remove_resources_ns.sh

# Clone load testing repository
git clone https://github.com/MohammadB88/genai-load-performance-testing.git
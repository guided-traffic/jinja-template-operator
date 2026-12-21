# Image URL to use for building/pushing image targets
IMG ?= guidedtraffic/jinja-template-operator:latest

# ENVTEST_K8S_VERSION refers to the version of kubebuilder assets to be downloaded by envtest binary.
ENVTEST_K8S_VERSION = 1.29.0

# Go commands
GOCMD = go
GOTEST = $(GOCMD) test
GOFMT = gofmt

# Coverage directory
COVERAGE_DIR = coverage

# Get the currently used golang install path (in GOPATH/bin, unless GOBIN is set)
ifeq (,$(shell go env GOBIN))
GOBIN=$(shell go env GOPATH)/bin
else
GOBIN=$(shell go env GOBIN)
endif

# Setting SHELL to bash allows bash commands like 'source' to be used
SHELL = /usr/bin/env bash -o pipefail
.SHELLFLAGS = -ec

.PHONY: all
all: build

##@ General

.PHONY: help
help: ## Display this help.
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z_0-9-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

##@ Development

.PHONY: fmt
fmt: ## Run go fmt against code.
	@echo "Formatting code..."
	$(GOFMT) -s -w .

.PHONY: vet
vet: ## Run go vet against code.
	go vet ./...

.PHONY: lint
lint: golangci-lint ## Run linting.
	@echo "Running static analysis..."
	go vet ./...
	$(GOFMT) -l .
	$(GOLANGCI_LINT) run

.PHONY: cyclo
cyclo: ## Run cyclomatic complexity analysis.
	@echo "Running cyclomatic complexity analysis (threshold: $(CYCLO_THRESHOLD))..."
	@which gocyclo > /dev/null || (echo "Installing gocyclo..." && go install github.com/fzipp/gocyclo/cmd/gocyclo@$(GOCYCLO_VERSION))
	@gocyclo -over $(CYCLO_THRESHOLD) -ignore "_test.go" . && echo "✅ All functions are below complexity threshold $(CYCLO_THRESHOLD)" || (echo "❌ Functions above complexity threshold $(CYCLO_THRESHOLD) found!" && gocyclo -over $(CYCLO_THRESHOLD) -ignore "_test.go" . && exit 1)

.PHONY: cyclo-report
cyclo-report: ## Show full cyclomatic complexity report (including tests).
	@echo "Cyclomatic complexity report (sorted by complexity):"
	@which gocyclo > /dev/null || (echo "Installing gocyclo..." && go install github.com/fzipp/gocyclo/cmd/gocyclo@$(GOCYCLO_VERSION))
	@gocyclo -top 20 .

.PHONY: lint-fix
lint-fix: golangci-lint ## Run golangci-lint linter and perform fixes.
	$(GOLANGCI_LINT) run --fix

.PHONY: test
test: fmt vet envtest ## Run tests.
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" go test ./... -coverprofile cover.out

.PHONY: test-unit
test-unit: envtest ## Run unit tests only.
	@echo "Running unit tests..."
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" $(GOTEST) -v -short ./...

.PHONY: test-unit-coverage
test-unit-coverage: envtest ## Run unit tests with coverage.
	@echo "Running unit tests with coverage..."
	@mkdir -p $(COVERAGE_DIR)
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" $(GOTEST) -v -short -coverprofile=$(COVERAGE_DIR)/unit.out -covermode=atomic ./...

.PHONY: test-integration
test-integration: envtest ## Run integration tests only.
	@echo "Running integration tests..."
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" $(GOTEST) -v -tags=integration -count=1 -timeout=60m ./test/integration/...

.PHONY: test-integration-coverage
test-integration-coverage: envtest ## Run integration tests with coverage.
	@echo "Running integration tests with coverage..."
	@mkdir -p $(COVERAGE_DIR)
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" $(GOTEST) -v -tags=integration -count=1 -timeout=60m -coverprofile=$(COVERAGE_DIR)/integration.out -covermode=atomic -coverpkg=./... ./test/integration/...

.PHONY: test-e2e
test-e2e: ## Run E2E tests against a running Kind cluster.
	@echo "Running E2E tests..."
	$(GOTEST) -v -tags=e2e -count=1 -timeout=30m ./test/e2e/...

.PHONY: kind-create
kind-create: ## Create a Kind cluster for local testing.
	@echo "Creating Kind cluster..."
	@echo 'kind: Cluster\napiVersion: kind.x-k8s.io/v1alpha4\nname: jinja-operator-test\nnodes:\n- role: control-plane' | sed 's/\\n/\n/g' > /tmp/kind-config.yaml
	kind create cluster --config /tmp/kind-config.yaml --wait 120s

.PHONY: kind-delete
kind-delete: ## Delete the Kind test cluster.
	@echo "Deleting Kind cluster..."
	-kind delete cluster --name jinja-operator-test

.PHONY: kind-load
kind-load: docker-build ## Build and load the operator image into Kind.
	@echo "Loading image into Kind cluster..."
	kind load docker-image ${IMG} --name jinja-operator-test

.PHONY: e2e-local
e2e-local: kind-create kind-load ## Run full E2E test locally with Kind.
	@echo "Installing operator via Helm..."
	helm install jinja-template-operator deploy/helm/jinja-template-operator \
		--namespace jinja-template-operator-system \
		--create-namespace \
		--values test/e2e/helm-values.yaml \
		--wait \
		--timeout 120s
	@echo "Running E2E tests..."
	$(MAKE) test-e2e
	@echo "Cleaning up..."
	$(MAKE) kind-delete

.PHONY: test-coverage
test-coverage: test ## Run tests and show coverage report.
	go tool cover -html=cover.out -o coverage.html

.PHONY: coverage
coverage: envtest ## Generate test coverage report.
	@echo "Generating coverage report..."
	@mkdir -p $(COVERAGE_DIR)
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" $(GOTEST) -coverprofile=$(COVERAGE_DIR)/coverage.out ./...
	$(GOCMD) tool cover -html=$(COVERAGE_DIR)/coverage.out -o $(COVERAGE_DIR)/coverage.html
	$(GOCMD) tool cover -func=$(COVERAGE_DIR)/coverage.out > $(COVERAGE_DIR)/coverage.txt
	@echo "Coverage report generated at $(COVERAGE_DIR)/coverage.html"
	@echo "Coverage summary:"
	@grep "total:" $(COVERAGE_DIR)/coverage.txt

.PHONY: coverage-ci
coverage-ci: envtest ## Generate CI coverage report.
	@echo "Generating CI coverage report..."
	@mkdir -p $(COVERAGE_DIR)
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" $(GOTEST) -coverprofile=$(COVERAGE_DIR)/coverage.out ./...
	$(GOCMD) tool cover -func=$(COVERAGE_DIR)/coverage.out > $(COVERAGE_DIR)/coverage.txt
	@grep "total:" $(COVERAGE_DIR)/coverage.txt
.PHONY: coverage-merge
coverage-merge: ## Merge unit and integration coverage profiles.
	@echo "Merging coverage profiles..."
	@mkdir -p $(COVERAGE_DIR)
	@# Install gocovmerge if not present
	@which gocovmerge > /dev/null || (echo "Installing gocovmerge..." && go install github.com/wadey/gocovmerge@latest)
	@# Merge coverage files
	gocovmerge $(COVERAGE_DIR)/unit.out $(COVERAGE_DIR)/integration.out > $(COVERAGE_DIR)/combined.out
	$(GOCMD) tool cover -func=$(COVERAGE_DIR)/combined.out > $(COVERAGE_DIR)/combined.txt
	@echo "Combined coverage:"
	@grep "total:" $(COVERAGE_DIR)/combined.txt

.PHONY: coverage-json
coverage-json: ## Generate coverage badge JSON for shields.io.
	@echo "Generating coverage badge JSON..."
	@mkdir -p .github/badges
	@COVERAGE=$$(grep "total:" $(COVERAGE_DIR)/combined.txt | awk '{print $$3}' | sed 's/%//'); \
	COLOR="red"; \
	if [ $$(echo "$$COVERAGE >= 80" | bc -l) -eq 1 ]; then COLOR="brightgreen"; \
	elif [ $$(echo "$$COVERAGE >= 60" | bc -l) -eq 1 ]; then COLOR="green"; \
	elif [ $$(echo "$$COVERAGE >= 40" | bc -l) -eq 1 ]; then COLOR="yellow"; \
	elif [ $$(echo "$$COVERAGE >= 20" | bc -l) -eq 1 ]; then COLOR="orange"; \
	fi; \
	echo "{\"schemaVersion\":1,\"label\":\"coverage\",\"message\":\"$$COVERAGE%\",\"color\":\"$$COLOR\"}" > .github/badges/coverage.json
	@echo "Badge JSON created at .github/badges/coverage.json"
	@cat .github/badges/coverage.json

##@ Security

.PHONY: gosec
gosec: ## Run gosec security scan.
	@echo "Running gosec security scan..."
	$(call go-install-versioned-tool,$(GOSEC),github.com/securego/gosec/v2/cmd/gosec,$(GOSEC_VERSION))
	GOFLAGS="-buildvcs=false" $(GOSEC) ./...

.PHONY: vuln
vuln: ## Check for vulnerabilities (fails on every called vulnerability).
	@echo "Checking for vulnerabilities..."
	$(call go-install-versioned-tool,$(GOVULNCHECK),golang.org/x/vuln/cmd/govulncheck,$(GOVULNCHECK_VERSION))
	GOFLAGS="-buildvcs=false" $(GOVULNCHECK) ./...

.PHONY: vuln-diff
vuln-diff: ## Fail only on called vulnerabilities that BASE_REF does not have (pull-request gate).
	@test -n "$(BASE_REF)" || { echo "BASE_REF is required, e.g. make vuln-diff BASE_REF=origin/main"; exit 1; }
	$(call go-install-versioned-tool,$(GOVULNCHECK),golang.org/x/vuln/cmd/govulncheck,$(GOVULNCHECK_VERSION))
	GOVULNCHECK="$(GOVULNCHECK)" hack/govulncheck-diff.sh "$(BASE_REF)"

##@ Code Generation

HELM_CHART_DIR = deploy/helm/jinja-template-operator
CRD_SOURCE = config/crd/bases/jto.gtrfc.com_jinjatemplates.yaml
CRD_HELM_TARGET = $(HELM_CHART_DIR)/templates/crd.yaml

.PHONY: test-release-tooling
test-release-tooling: ## Render notes and publish a release against local stand-ins with the installed semantic-release plugins (needs npm ci).
	node hack/verify-release-tooling.mjs

.PHONY: sync-helm-crd
sync-helm-crd: ## Sync generated CRD into Helm chart (single source of truth: config/crd/bases/).
	@echo "Syncing CRD to Helm chart..."
	@awk '/^  name: jinjatemplates\.jto\.gtrfc\.com$$/ { \
		print; \
		print "  labels:"; \
		print "    {{- include \"jinja-template-operator.labels\" . | nindent 4 }}"; \
		next \
	} {print}' $(CRD_SOURCE) > $(CRD_HELM_TARGET)
	@echo "CRD synced to $(CRD_HELM_TARGET)"

##@ Build

.PHONY: build
build: fmt vet ## Build manager binary.
	go build -o bin/manager cmd/main.go

.PHONY: run
run: fmt vet ## Run a controller from your host.
	go run ./cmd/main.go --zap-log-level=debug

.PHONY: docker-build
docker-build: ## Build docker image with the manager.
	docker build -f Containerfile -t ${IMG} .

.PHONY: docker-push
docker-push: ## Push docker image with the manager.
	docker push ${IMG}

.PHONY: docker-buildx
docker-buildx: ## Build and push docker image for cross-platform support.
	- docker buildx create --name project-builder
	docker buildx use project-builder
	docker buildx build -f Containerfile --push --platform=linux/amd64,linux/arm64 --tag ${IMG} .
	docker buildx rm project-builder

##@ Deployment

ifndef ignore-not-found
  ignore-not-found = false
endif

.PHONY: install
install: kustomize ## Install CRDs into the K8s cluster specified in ~/.kube/config.
	$(KUSTOMIZE) build config/rbac | kubectl apply -f -

.PHONY: uninstall
uninstall: kustomize ## Uninstall CRDs from the K8s cluster specified in ~/.kube/config.
	$(KUSTOMIZE) build config/rbac | kubectl delete --ignore-not-found=$(ignore-not-found) -f -

.PHONY: deploy
deploy: kustomize ## Deploy controller to the K8s cluster specified in ~/.kube/config.
	cd config/manager && $(KUSTOMIZE) edit set image controller=${IMG}
	$(KUSTOMIZE) build config/default | kubectl apply -f -

.PHONY: undeploy
undeploy: kustomize ## Undeploy controller from the K8s cluster specified in ~/.kube/config.
	$(KUSTOMIZE) build config/default | kubectl delete --ignore-not-found=$(ignore-not-found) -f -

##@ Dependencies

## Location to install dependencies to
LOCALBIN ?= $(shell pwd)/bin
$(LOCALBIN):
	mkdir -p $(LOCALBIN)

## Tool Binaries
KUSTOMIZE ?= $(LOCALBIN)/kustomize
ENVTEST ?= $(LOCALBIN)/setup-envtest
GOLANGCI_LINT ?= $(LOCALBIN)/golangci-lint-$(GOLANGCI_LINT_VERSION)
GOSEC ?= $(LOCALBIN)/gosec-$(GOSEC_VERSION)
GOVULNCHECK ?= $(LOCALBIN)/govulncheck-$(GOVULNCHECK_VERSION)

## Tool Versions
# Versions annotated with "# renovate:" are updated by Renovate (see the
# matching customManager in renovate.json); the line below the annotation must
# stay the assignment. Static analysers built against an older
# golang.org/x/tools cannot read the export data of a newer Go toolchain, so
# these have to keep pace with the Go version.
KUSTOMIZE_VERSION ?= v5.3.0
ENVTEST_VERSION ?= release-0.19
# renovate: datasource=go depName=github.com/golangci/golangci-lint/v2
GOLANGCI_LINT_VERSION ?= v2.16.0
# Pseudo-version of gosec main: v2.29.0 is built with golang.org/x/tools
# v0.49.0 and fails on Go >= 1.27.2 export data ("export data version 5 is
# greater than maximum supported version 4"). Renovate replaces it with the
# next tagged release.
# renovate: datasource=go depName=github.com/securego/gosec/v2
GOSEC_VERSION ?= v2.30.0
# renovate: datasource=go depName=golang.org/x/vuln
GOVULNCHECK_VERSION ?= v1.11.0
GOCYCLO_VERSION ?= v0.6.0

# Cyclomatic complexity threshold (recommended: 10-15)
CYCLO_THRESHOLD ?= 15

.PHONY: kustomize
kustomize: $(KUSTOMIZE) ## Download kustomize locally if necessary.
$(KUSTOMIZE): $(LOCALBIN)
	$(call go-install-tool,$(KUSTOMIZE),sigs.k8s.io/kustomize/kustomize/v5,$(KUSTOMIZE_VERSION))

.PHONY: envtest
envtest: $(ENVTEST) ## Download setup-envtest locally if necessary.
$(ENVTEST): $(LOCALBIN)
	$(call go-install-tool,$(ENVTEST),sigs.k8s.io/controller-runtime/tools/setup-envtest,$(ENVTEST_VERSION))

.PHONY: golangci-lint
golangci-lint: ## Download golangci-lint locally if necessary.
	$(call go-install-versioned-tool,$(GOLANGCI_LINT),github.com/golangci/golangci-lint/v2/cmd/golangci-lint,$(GOLANGCI_LINT_VERSION))

# go-install-tool will 'go install' any package with custom target and target path
define go-install-tool
@[ -f $(1) ] || { \
set -e; \
package=$(2)@$(3) ;\
echo "Downloading $${package}" ;\
GOBIN=$(LOCALBIN) go install $${package} ;\
}
endef

# go-install-versioned-tool installs package $(2)@$(3) as the binary $(1),
# whose name carries the version: a bumped *_VERSION installs the new release
# instead of reusing a stale binary, and a tool that happens to be on PATH is
# never picked up in its place.
define go-install-versioned-tool
@[ -x "$(1)" ] || { \
set -e; \
echo "Downloading $(2)@$(3)"; \
tmpdir=$$(mktemp -d); \
GOBIN="$$tmpdir" go install $(2)@$(3); \
mkdir -p "$(dir $(1))"; \
mv "$$tmpdir"/* "$(1)"; \
rm -rf "$$tmpdir"; \
}
endef

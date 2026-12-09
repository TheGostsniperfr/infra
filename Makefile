.PHONY: check test memory-budget

check: test memory-budget

test:
	cd tools/memory-budget && go vet ./... && go test ./...

# Renders every Application with kustomize and helm, then checks the memory budget
# (docs/capacity/memory-budget.md).
memory-budget:
	cd tools/memory-budget && go run . -repo ../..

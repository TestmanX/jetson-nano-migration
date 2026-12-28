# Acknowledgements

This kit builds on the following projects and tools. They retain their own
licenses and copyrights.

- **llama.cpp** — <https://github.com/ggml-org/llama.cpp> (MIT). The inference
  engine; `08-llamacpp-build.sh` clones and builds revision `23106f9` (b5050)
  with CUDA patches for Maxwell / CUDA 10.2.
- **kreier / llama.cpp-jetson** — <https://github.com/kreier/llama.cpp-jetson>
  (MIT). The CUDA 10.2 b5050 build recipe (`gcc 8.5`, `stdc++fs` /
  `--copy-dt-needed-entries` link flags, `kvalues_iq4nl` `constexpr`, commenting
  `__builtin_assume`, `cuda_bf16` Option A stubs, CMake CUDA flags) adapted and
  scripted into `08-llamacpp-build.sh`.
- **NVIDIA Jetson Linux (L4T) / JetPack 4.6.1** — the
  `jetson-nano-jp461` SD image, CUDA 10.2, cuDNN, TensorRT, VPI, the 4.9 L4T
  kernel and `/usr/local/cuda`; the Jetson Linux Vulkan notes at
  <https://developer.nvidia.com/embedded/vulkan>.
- **Khronos Vulkan Loader / Tools** — <https://github.com/KhronosGroup/Vulkan-Loader>
  and <https://github.com/KhronosGroup/Vulkan-Tools>; the upstream projects
  behind Ubuntu's `libvulkan1` and `vulkan-tools` packages used by
  `13-vulkan-setup.sh`.
- **Ubuntu / Canonical** — Ubuntu 18.04/20.04/22.04, `do-release-upgrade`,
  `unattended-upgrades`, Ubuntu Pro / ESM, `docker.io`, and the other
  distribution packages the kit configures.
- **GNU GCC** — <https://gcc.gnu.org/>; `gcc85-build.sh` downloads and builds
  GCC 8.5.0 from <https://ftp.gnu.org/gnu/gcc/gcc-8.5.0/> for nvcc 10.2.

The default model is **Gemma 3 1B IT (Q4_K_M)**, downloaded at runtime from
<https://huggingface.co/ggml-org/gemma-3-1b-it-GGUF>. The model weights are not
part of this repository and remain subject to their own license/terms.

The migration runner, phase scripts, failure catalogue and documentation in this
repository were written and tested on a Jetson Nano 4 GB development kit
(`jetson-nano-jp461` image). They are released under the MIT License (see
`LICENSE`); if you build on this work, keep the copyright notice and this file.

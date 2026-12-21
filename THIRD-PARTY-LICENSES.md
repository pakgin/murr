# Third-party licenses

murr is MIT-licensed (see [LICENSE](LICENSE)). `murr-engine` includes the components below; `murr` includes none of them. They come from transcribe.cpp v0.6.0, whose `ggml/` directory holds ggml at commit `2ca3266` with transcribe.cpp's patches. The list covers everything in upstream's prebuilt `transcribe-native` bundles: macOS arm64 with Metal, and Linux x86_64 and aarch64 with the CPU variants and Vulkan, each with all 25 families ([ROADMAP.md](ROADMAP.md) section 7.3). A build from the source that `build.zig.zon` pins compiles a subset of the same files. Paths are in the transcribe.cpp package unless a row names another project, and [Audit method](#audit-method) says how the list was made.

Each license text is copied from that package where it vendors one. Otherwise it comes from the original project, at the repository and revision its section names.

| Component | License | Where it comes from |
| --- | --- | --- |
| ggml | MIT | transcribe.cpp `ggml/`, see `ggml/UPSTREAM` |
| transcribe.cpp | MIT | `src/` and `include/`, and its patches to ggml, listed in `ggml/UPSTREAM` |
| llamafile tinyBLAS | MIT | `ggml/src/ggml-cpu/llamafile/sgemm.cpp` |
| YaRN RoPE scaling | MIT | `rope_yarn` in `ggml/src/ggml-cpu/ops.cpp`, `ggml/src/ggml-metal/kernels/rope.metal` and `ggml/src/ggml-vulkan/vulkan-shaders/rope_funcs.glsl`, and `ggml_rope_yarn_corr_dims` in `ggml/src/ggml.c` |
| Arm Optimized Routines | MIT OR Apache-2.0 WITH LLVM-exception | `ggml_v_expf` in `ggml/src/ggml-cpu/vec.h`, in every CPU library |
| OpenVINO | Apache-2.0 | `exp_ps_sve` in `ggml/src/ggml-cpu/vec.h`, in the Linux aarch64 CPU variants with SVE |
| FP16 | MIT | `ggml_compute_fp16_to_fp32` and `ggml_compute_fp32_to_fp16` in `ggml/src/ggml-impl.h` |
| Vulkan-Headers | Apache-2.0 | Vulkan-Headers' `vulkan/vulkan.hpp` and `vulkan/vulkan_core.h`, which `ggml/src/ggml-vulkan/` compiles into the Linux Vulkan module |
| SPIRV-Headers | MIT (Khronos) | SPIRV-Headers' `spirv/unified1/spirv.hpp`, which `ggml/src/ggml-vulkan/` compiles into the Linux Vulkan module |
| miniz | MIT | `src/third_party/miniz/`, see its `UPSTREAM` |
| Silero VAD | MIT | `src/transcribe-vad.cpp` translates its `get_speech_timestamps_from_probs`, see `src/third_party/silero_vad/UPSTREAM` |
| llama.cpp | MIT | `src/transcribe-unicode.cpp`, and the tables in `src/transcribe-unicode-data.cpp` |
| whisper.cpp | MIT | the FFT in `src/transcribe-mel.cpp` and its copy in `src/arch/gigaam/mel.cpp`, and the language table in `src/arch/whisper/bin_load.cpp` |
| Unicode Character Database | Unicode-3.0 | the tables in `src/transcribe-unicode-data.cpp`, which llama.cpp generated from it, and `src/arch/cohere_v2/unicode_data.inc`, generated from UCD 15.1.0 and 17.0.0 |
| Hugging Face transformers | Apache-2.0 | Whisper's segment and timestamp decoding in `src/arch/whisper/model.cpp`, ported from `generation_whisper.py` and `WhisperTimeStampLogitsProcessor`. In `src/arch/cohere_v2/`: the word timestamps in `align.cpp`, from `CohereAsrV2Processor.align_word_timestamps`; the long-audio chunking in `longform.cpp`, from `CohereAsrFeatureExtractor`'s energy chunker; and the CTC text rules in `text.cpp`, from `processing_cohere_asr_v2.py` |
| Hugging Face tokenizers | Apache-2.0 | in `src/arch/cohere_v2/text.cpp`: the BPE merges (`merge_word` and `Word::merge_all`), the Precompiled normalizer's per-grapheme rule, the Replace, ByteFallback, Fuse and Strip decoders, and `Tokenizer::decode` |
| spm_precompiled | Apache-2.0 | `charsmap_transform` in `src/arch/cohere_v2/text.cpp`, from `Precompiled::transform` and its double-array prefix search |
| NVIDIA NeMo | Apache-2.0 | the speaker cache and FIFO streaming in `src/arch/sortformer/stream.cpp` and `src/arch/nemotron3_diar/stream.cpp`, ported from `sortformer_modules.py` |
| PyTorch | BSD-3-Clause | `aten_topk_indices` in `src/arch/nemotron3_diar/stream.cpp`, from ATen's `TopKImpl.h`, and the log-softmax and log-sigmoid reductions in `src/arch/cohere_v2/align.cpp`, from ATen's CPU kernels |
| torchaudio | BSD-2-Clause | `forced_align_impl` and `merge_tokens` in `src/arch/cohere_v2/align.cpp`, from torchaudio's CPU `forced_align` and `merge_tokens` |
| Sleef | BSL-1.0 | the scalar port of `xlogf_u1` in `src/arch/nemotron3_diar/torch_logf.h`, and of `xexpf`, `xlogf_u1`, `xlog1pf` and the `df.h` helpers in `src/arch/cohere_v2/align.cpp` |

One port has no entry. `src/arch/parakeet/longform.h` says that the pause segmenter in `longform.cpp`, which parakeet checkpoints with a VAD head use for long audio, is a port of `segment.py` and `vad.py` from kestrel 0.9.1 (https://github.com/m87-labs/kestrel). kestrel names no license: its repository has no license file, and its PyPI release declares none and its source archive holds none. There is no text to list until its authors state its terms.

## ggml

```
MIT License

Copyright (c) 2023-2026 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## transcribe.cpp

```
MIT License

Copyright (c) 2026 The transcribe.cpp authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## llamafile tinyBLAS

```
Copyright 2024 Mozilla Foundation

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS
BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN
ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## YaRN RoPE scaling

`ops.cpp` and `rope.metal` port YaRN from LlamaYaRNScaledRotaryEmbedding.py (https://github.com/jquesnelle/yarn) and mark it "MIT licensed. Copyright (c) 2023 Jeffrey Quesnelle and Bowen Peng." `rope_funcs.glsl` and `ggml_rope_yarn_corr_dims` in `ggml.c` carry the same code without the notice.

```
MIT License

Copyright (c) 2023 Jeffrey Quesnelle and Bowen Peng

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Arm Optimized Routines

`vec.h` marks its NEON, AVX-512, AVX2 and SSE2 versions of `ggml_v_expf` "adapted from arm limited optimized routine", and its SVE version uses the same constants. The error bound in the comment is the one in `v_expf.c` from ARM-software/optimized-routines (https://github.com/ARM-software/optimized-routines). ggml names no revision and no license. The project is licensed MIT OR Apache-2.0 WITH LLVM-exception, and the text below is the MIT option from its LICENSE, which is the same file at tags v24.01 and v26.07.

```
MIT License

Copyright (c) 1999-2022, Arm Limited.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## OpenVINO

`vec.h` says `exp_ps_sve` "was borrowed from" `src/plugins/intel_cpu/src/nodes/kernels/scaled_attn/common.hpp` in openvinotoolkit/openvino (https://github.com/openvinotoolkit/openvino), on its `master` branch with no revision. The function at that path now differs from ggml's copy, so the revision ggml took is not known. At tag 2026.5.1 the file carries the notice below, and OpenVINO's LICENSE is word for word the license text under [Hugging Face transformers](#hugging-face-transformers), without its copyright line. The repository has no NOTICE file.

```
Copyright (C) 2018-2026 Intel Corporation
SPDX-License-Identifier: Apache-2.0
```

## FP16

`ggml-impl.h` cites https://github.com/Maratyszcza/FP16 for its half-precision conversions, and `ggml_compute_fp16_to_fp32` and `ggml_compute_fp32_to_fp16` keep the constants and names of FP16's `fp16_ieee_to_fp32_value` and `fp16_ieee_from_fp32_value`, such as `exp_offset`, `magic_mask` and `denormalized_cutoff`. ggml names no revision. The text is FP16's LICENSE at commit `782eea1`.

```
The MIT License (MIT)

Copyright (c) 2017 Facebook Inc.
Copyright (c) 2017 Georgia Institute of Technology
Copyright 2019 Google LLC

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## Vulkan-Headers

The Linux Vulkan module compiles `vulkan/vulkan.hpp`, the headers it includes, and `vulkan/vulkan_core.h` from KhronosGroup/Vulkan-Headers (https://github.com/KhronosGroup/Vulkan-Headers) at tag `vulkan-sdk-1.4.350.0`, which upstream's `scripts/ci/manylinux-vulkan-toolchain.sh` pins, and it carries code from `vulkan.hpp`'s inline functions. Both headers carry the notice below. `vulkan.hpp` is licensed Apache-2.0 OR MIT and `vulkan_core.h` Apache-2.0, so Apache-2.0 covers both. `LICENSES/Apache-2.0.txt` at that tag is word for word the license text under [Hugging Face transformers](#hugging-face-transformers), without its copyright line. The repository has no NOTICE file.

```
Copyright 2015-2026 The Khronos Group Inc.
```

## SPIRV-Headers

The Linux Vulkan module compiles `spirv/unified1/spirv.hpp` from KhronosGroup/SPIRV-Headers (https://github.com/KhronosGroup/SPIRV-Headers) at tag `vulkan-sdk-1.4.350.0` for its enum constants. The header says "Copyright: 2014-2024 The Khronos Group Inc." and "License: MIT". The text below is the first part of the repository's LICENSE at that tag, which covers every file the later parts don't name.

```
Copyright (c) 2015-2024 The Khronos Group Inc.

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and/or associated documentation files (the
"Materials"), to deal in the Materials without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Materials, and to
permit persons to whom the Materials are furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be included
in all copies or substantial portions of the Materials.

MODIFICATIONS TO THIS FILE MAY MEAN IT NO LONGER ACCURATELY REFLECTS
KHRONOS STANDARDS. THE UNMODIFIED, NORMATIVE VERSIONS OF KHRONOS
SPECIFICATIONS AND HEADER INFORMATION ARE LOCATED AT
   https://www.khronos.org/registry/

THE MATERIALS ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
MATERIALS OR THE USE OR OTHER DEALINGS IN THE MATERIALS.
```

## miniz

```
Copyright 2013-2014 RAD Game Tools and Valve Software
Copyright 2010-2014 Rich Geldreich and Tenacious Software LLC

All Rights Reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## Silero VAD

```
MIT License

Copyright (c) 2020-present Silero Team

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## llama.cpp and whisper.cpp

Both carry the MIT license that ggml carries, word for word: "Copyright (c) 2023-2026 The ggml authors". The text is under [ggml](#ggml).

## Unicode Character Database

The text is SPDX's copy of the Unicode License v3.

```
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2023 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```

## Hugging Face transformers

The text is the same file as transformers' LICENSE at tag v5.27.1 (https://github.com/huggingface/transformers), which includes the Cohere Transcribe 2 processor and feature extractor that cohere_v2 ports. cohere_v2 was checked against a pre-release of Cohere's implementation, 5.24.0.dev0 at `213897d6`, which is not in the transformers repository. At v5.27.1, `processing_cohere_asr_v2.py` carries "Copyright 2026 Cohere and the HuggingFace Inc. team. All rights reserved." and `feature_extraction_cohere_asr.py` carries "Copyright 2025 The HuggingFace Inc. team. All rights reserved." The repository has no NOTICE file.

```
Copyright 2018- The Hugging Face team. All rights reserved.

                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright [yyyy] [name of copyright owner]

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
```

## Hugging Face tokenizers and spm_precompiled

cohere_v2 was checked against tokenizers 0.23.3 and the spm_precompiled 0.1.4 it uses. tokenizers' LICENSE at tag v0.23.3 (https://github.com/huggingface/tokenizers) and spm_precompiled's LICENSE at commit `c00612e` (https://github.com/huggingface/spm_precompiled), whose `Cargo.toml` has version 0.1.4, are word for word the license text under [Hugging Face transformers](#hugging-face-transformers), without its copyright line. spm_precompiled has no tags. Neither repository has a NOTICE file, and the ported files carry no copyright notice.

## NVIDIA NeMo

sortformer ports NVIDIA-NeMo/NeMo (https://github.com/NVIDIA-NeMo/NeMo) at commit `6967f48`, nemo-toolkit 2.8.0rc0, and nemotron3_diar ports NVIDIA-NeMo/Speech (https://github.com/NVIDIA-NeMo/Speech) at commit `cf724ac`, nemo 3.1.0. `sortformer_modules.py` carries the first notice below in NeMo and the second in Speech. Both repositories' LICENSE at those commits is word for word the license text under [Hugging Face transformers](#hugging-face-transformers), without its copyright line. NeMo has no NOTICE file. Speech has a THIRD-PARTY-NOTICES file, which does not cover `sortformer_modules.py`.

```
Copyright (c) 2025, NVIDIA CORPORATION.  All rights reserved.

SPDX-FileCopyrightText: Copyright (c) 2025, NVIDIA CORPORATION & AFFILIATES.  All rights reserved.
```

## PyTorch

nemotron3_diar was checked against PyTorch 2.14.0 and cohere_v2 against 2.15.0. `TopKImpl.h` and LICENSE are the same files at both tags. The text is LICENSE at tag v2.15.0 (https://github.com/pytorch/pytorch).

```
From PyTorch:

Copyright (c) 2016-     Facebook, Inc            (Adam Paszke)
Copyright (c) 2014-     Facebook, Inc            (Soumith Chintala)
Copyright (c) 2011-2014 Idiap Research Institute (Ronan Collobert)
Copyright (c) 2012-2014 Deepmind Technologies    (Koray Kavukcuoglu)
Copyright (c) 2011-2012 NEC Laboratories America (Koray Kavukcuoglu)
Copyright (c) 2011-2013 NYU                      (Clement Farabet)
Copyright (c) 2006-2010 NEC Laboratories America (Ronan Collobert, Leon Bottou, Iain Melvin, Jason Weston)
Copyright (c) 2006      Idiap Research Institute (Samy Bengio)
Copyright (c) 2001-2004 Idiap Research Institute (Ronan Collobert, Samy Bengio, Johnny Mariethoz)

From Caffe2:

Copyright (c) 2016-present, Facebook Inc. All rights reserved.

All contributions by Facebook:
Copyright (c) 2016 Facebook Inc.

All contributions by Google:
Copyright (c) 2015 Google Inc.
All rights reserved.

All contributions by Yangqing Jia:
Copyright (c) 2015 Yangqing Jia
All rights reserved.

All contributions by Kakao Brain:
Copyright 2019-2020 Kakao Brain

All contributions by Cruise LLC:
Copyright (c) 2022 Cruise LLC.
All rights reserved.

All contributions by Tri Dao:
Copyright (c) 2024 Tri Dao.
All rights reserved.

All contributions by Arm:
Copyright (c) 2021, 2023-2025 Arm Limited and/or its affiliates

All contributions from Caffe:
Copyright(c) 2013, 2014, 2015, the respective contributors
All rights reserved.

All other contributions:
Copyright(c) 2015, 2016 the respective contributors
All rights reserved.

Caffe2 uses a copyright model similar to Caffe: each contributor holds
copyright over their contributions to Caffe2. The project versioning records
all such contribution and copyright details. If a contributor wants to further
mark their specific copyright on a particular contribution, they should
indicate their copyright solely in the commit message of the change when it is
committed.

All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

3. Neither the names of Facebook, Deepmind Technologies, NYU, NEC Laboratories America
   and IDIAP Research Institute nor the names of its contributors may be
   used to endorse or promote products derived from this software without
   specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.
```

## torchaudio

cohere_v2 was checked against torchaudio 2.11.1. The text is LICENSE at tag v2.11.1 of pytorch/audio (https://github.com/pytorch/audio).

```
BSD 2-Clause License

Copyright (c) 2017 Facebook Inc. (Soumith Chintala),
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

* Redistributions of source code must retain the above copyright notice, this
  list of conditions and the following disclaimer.

* Redistributions in binary form must reproduce the above copyright notice,
  this list of conditions and the following disclaimer in the documentation
  and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Sleef

The ports follow Sleef as PyTorch 2.14.0 and 2.15.0 vendor it in `third_party/sleef`: shibatch/sleef (https://github.com/shibatch/sleef) at commit `5a1d179`, SLEEF 3.8. At that commit `src/libm/sleefsp.c`, which holds `xexpf`, `xlogf_u1` and `xlog1pf`, carries the first notice below and `src/common/df.h` the second. The license text is `LICENSE.txt`.

```
Copyright Naoki Shibata and contributors 2010 - 2021.
Copyright Naoki Shibata and contributors 2010 - 2024.

Boost Software License - Version 1.0 - August 17th, 2003

Permission is hereby granted, free of charge, to any person or organization
obtaining a copy of the software and accompanying documentation covered by
this license (the "Software") to use, reproduce, display, distribute,
execute, and transmit the Software, and to prepare derivative works of the
Software, and to permit third-parties to whom the Software is furnished to
do so, all subject to the following:

The copyright notices in the Software and this entire statement, including
the above license grant, this restriction and the following disclaimer,
must be included in all copies of the Software, in whole or in part, and
all derivative works of the Software, unless such copies or derivative
works are solely in the form of machine-executable object code generated by
a source language processor.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE, TITLE AND NON-INFRINGEMENT. IN NO EVENT
SHALL THE COPYRIGHT HOLDERS OR ANYONE DISTRIBUTING THE SOFTWARE BE LIABLE
FOR ANY DAMAGES OR OTHER LIABILITY, WHETHER IN CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

## Audit method

A transcribe.cpp upgrade repeats these steps against the new tag and updates the list above.

1. Find what the bundles contain. The wheel lanes in `pyproject.toml` set the build flags, and the `SKBUILD` block and the forced ggml options in `CMakeLists.txt` fix the rest. `ggml/src/CMakeLists.txt` and `ggml/src/ggml-cpu/CMakeLists.txt` list the CPU variants and their sources, and `scripts/ci/` pins the Vulkan headers. For v0.6.0 the bundles hold every family, ggml-base, ggml's CPU backend with llamafile (one library on macOS, 14 variants on Linux x86_64 and 8 on aarch64), Metal on macOS and Vulkan on Linux. OpenMP, BLAS, KleidiAI and the other ggml backends are off.
2. Check the built bundles against that: their file lists, the libraries each one links (`otool -L`, the ELF `NEEDED` entries), and their strings and symbols, such as `kai_` for KleidiAI and `GOMP_` for OpenMP. Read each bundle's `licenses/` directory.
3. Search every file the bundles compile, including the headers the build takes from outside the package, for copyright lines, SPDX tags, upstream URLs, `UPSTREAM` files, and the words port, adapted, borrowed, based on, derived, translated, reproduces and ref. Read the leading comment of every file under `src/arch/`.
4. List a component when the bundles contain its files, or code that carries its notice, says it was copied, ported, translated, adapted or borrowed from it, or turns out on comparison to be a copy of it. Leave out ggml graphs that rebuild a model from its reference implementation, code that only matches a reference's results or follows a published algorithm or file format, prompts and constants taken from model configurations, model weights (`models/` covers them), and what the bundles don't contain: `scripts/`, `tools/`, `bindings/`, `tests/`, and ggml code behind options the bundles turn off. System libraries that the bundles link at load time need no entry, and neither do the parts of the GCC runtime that its runtime library exception covers.
5. Copy each license text from the vendored copy, or else from the original project's LICENSE at the revision the port names, or at a named tag or commit when it names none. Add the NOTICE file of an Apache-2.0 project that has one. Name the repository and revision in the component's section.

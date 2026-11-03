/*************************************************************************

  Copyright 2011-2015 Ibrahim Sha'ath

  This file is part of LibKeyFinder.

  LibKeyFinder is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  LibKeyFinder is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with LibKeyFinder.  If not, see <http://www.gnu.org/licenses/>.

*************************************************************************/

#include "fftadapter.h"

// Included here to allow substitution of a separate implementation .cpp
#include <cmath>
#include <cstring>
#include <vector>
#include "kiss_fft.h"

// Stickmate: FFTW replaced with kissfft (bundled with qm-dsp) so no extra library is needed.
// Semantics match fftw r2c / c2r as used by libkeyfinder.

namespace KeyFinder {

  class FftAdapterPrivate {
  public:
    std::vector<kiss_fft_cpx> in, out;
    kiss_fft_cfg cfg;
  };

  FftAdapter::FftAdapter(unsigned int inFrameSize) : priv(new FftAdapterPrivate) {
    frameSize = inFrameSize;
    priv->in.assign(frameSize, kiss_fft_cpx{0, 0});
    priv->out.assign(frameSize, kiss_fft_cpx{0, 0});
    priv->cfg = kiss_fft_alloc((int)frameSize, 0, nullptr, nullptr);
  }

  FftAdapter::~FftAdapter() {
    kiss_fft_free(priv->cfg);
    delete priv;
  }

  unsigned int FftAdapter::getFrameSize() const { return frameSize; }

  void FftAdapter::setInput(unsigned int i, double real) {
    if (i >= frameSize) throw Exception("Cannot set out-of-bounds sample");
    if (!std::isfinite(real)) throw Exception("Cannot set sample to NaN");
    priv->in[i].r = real;
    priv->in[i].i = 0;
  }

  // fftw r2c only fills bins 0..n/2; the rest stay zero.
  double FftAdapter::getOutputReal(unsigned int i) const {
    if (i >= frameSize) throw Exception("Cannot get out-of-bounds sample");
    return i <= frameSize / 2 ? priv->out[i].r : 0.0;
  }

  double FftAdapter::getOutputImaginary(unsigned int i) const {
    if (i >= frameSize) throw Exception("Cannot get out-of-bounds sample");
    return i <= frameSize / 2 ? priv->out[i].i : 0.0;
  }

  double FftAdapter::getOutputMagnitude(unsigned int i) const {
    return sqrt(pow(getOutputReal(i), 2) + pow(getOutputImaginary(i), 2));
  }

  void FftAdapter::execute() {
    kiss_fft(priv->cfg, priv->in.data(), priv->out.data());
  }

  // ================================= INVERSE =================================

  class InverseFftAdapterPrivate {
  public:
    std::vector<kiss_fft_cpx> in, tmp, out;
    kiss_fft_cfg cfg;
  };

  InverseFftAdapter::InverseFftAdapter(unsigned int inFrameSize) : priv(new InverseFftAdapterPrivate) {
    frameSize = inFrameSize;
    priv->in.assign(frameSize, kiss_fft_cpx{0, 0});
    priv->tmp.assign(frameSize, kiss_fft_cpx{0, 0});
    priv->out.assign(frameSize, kiss_fft_cpx{0, 0});
    priv->cfg = kiss_fft_alloc((int)frameSize, 1, nullptr, nullptr);
  }

  InverseFftAdapter::~InverseFftAdapter() {
    kiss_fft_free(priv->cfg);
    delete priv;
  }

  unsigned int InverseFftAdapter::getFrameSize() const { return frameSize; }

  void InverseFftAdapter::setInput(unsigned int i, double real, double imag) {
    if (i >= frameSize) throw Exception("Cannot set out-of-bounds sample");
    if (!std::isfinite(real) || !std::isfinite(imag)) throw Exception("Cannot set sample to NaN");
    priv->in[i].r = real;
    priv->in[i].i = imag;
  }

  double InverseFftAdapter::getOutput(unsigned int i) const {
    if (i >= frameSize) throw Exception("Cannot get out-of-bounds sample");
    return priv->out[i].r / frameSize;
  }

  void InverseFftAdapter::execute() {
    // fftw c2r reads bins 0..n/2 and assumes Hermitian symmetry for the rest.
    unsigned int n = frameSize;
    for (unsigned int k = 0; k <= n / 2; k++) priv->tmp[k] = priv->in[k];
    for (unsigned int k = 1; k < (n + 1) / 2; k++) {
      priv->tmp[n - k].r = priv->in[k].r;
      priv->tmp[n - k].i = -priv->in[k].i;
    }
    priv->tmp[0].i = 0;
    if (n % 2 == 0) priv->tmp[n / 2].i = 0;
    kiss_fft(priv->cfg, priv->tmp.data(), priv->out.data());
  }

}

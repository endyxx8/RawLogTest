"""Převede volně použitelné modely do formátu Core ML. Běží v cloudu na Linuxu, výsledek je v GitHub Release „modely“.
Hloubka: Depth Anything V2 Small (Apache-2.0). Vlasy a jemné hrany: ViTMatte Small (Apache-2.0 / MIT)."""
import sys, numpy as np, torch, coremltools as ct
from transformers import AutoModelForDepthEstimation, VitMatteForImageMatting

torch.set_grad_enabled(False)

# Tabulka poloh se zvětšuje bikubicky, což Core ML neumí. Rozměr je pevný a tabulka na obrazu nezávisí,
# takže se spočítá už tady a do modelu jde jako hotová čísla.
_interpolate = torch.nn.functional.interpolate


def interpolate(value, *args, **kwargs):
    result = _interpolate(value, *args, **kwargs)
    if kwargs.get("mode") == "bicubic":
        return torch.from_numpy(result.detach().numpy().copy())
    return result


torch.nn.functional.interpolate = interpolate


class Depth(torch.nn.Module):
    """Obraz 0-1 v RGB -> relativní převrácená vzdálenost, větší je blíž."""

    def __init__(self):
        super().__init__()
        self.net = AutoModelForDepthEstimation.from_pretrained("depth-anything/Depth-Anything-V2-Small-hf").eval()
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))

    def forward(self, image):
        return self.net(pixel_values=(image - self.mean) / self.std, return_dict=False)[0].unsqueeze(1)


class Matte(torch.nn.Module):
    """Obraz 0-1 v RGB a odhad (0 pozadí, 0,5 nejisté, 1 popředí) -> krytí 0-1."""

    def __init__(self):
        super().__init__()
        self.net = VitMatteForImageMatting.from_pretrained("hustvl/vitmatte-small-distinctions-646").eval()

    def forward(self, image, trimap):
        return self.net(pixel_values=torch.cat([image * 2 - 1, trimap], 1), return_dict=False)[0]


def convert(name, module, shapes, output):
    example = tuple(torch.rand(*s) for s in shapes.values())
    traced = torch.jit.trace(module.eval(), example, strict=False)
    model = ct.convert(traced, inputs=[ct.TensorType(name=n, shape=s, dtype=np.float16) for n, s in shapes.items()],
                       outputs=[ct.TensorType(name=output, dtype=np.float16)],
                       minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16)
    model.save(name + ".mlpackage")
    print(name, "hotovo")


if __name__ == "__main__":
    # Na šířku i na výšku, aby se obraz nemusel deformovat. 4:3 je Open Gate, 16:9 se doplní okrajem.
    depth = Depth()
    convert("HloubkaSirka", depth, {"image": (1, 3, 392, 518)}, "depth")
    convert("HloubkaVyska", depth, {"image": (1, 3, 518, 392)}, "depth")
    matte = Matte()
    convert("VlasySirka", matte, {"image": (1, 3, 768, 1024), "trimap": (1, 1, 768, 1024)}, "alpha")
    convert("VlasyVyska", matte, {"image": (1, 3, 1024, 768), "trimap": (1, 1, 1024, 768)}, "alpha")

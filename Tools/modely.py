"""Převede volně použitelné modely do formátu Core ML. Běží v cloudu na Linuxu, výsledek je v GitHub Release „modely“.
Hloubka: Depth Anything V2 Small (Apache-2.0). Vlasy a jemné hrany: ViTMatte Small (Apache-2.0 / MIT)."""
import sys, numpy as np, torch, coremltools as ct
import coremltools.optimize.coreml as cto
from transformers import AutoModelForDepthEstimation, VitMatteForImageMatting

torch.set_grad_enabled(False)

# Tabulky poloh se zvětšují bikubicky, což Core ML neumí. Rozměr je pevný a tabulky na obrazu nezávisí,
# takže se spočítají při zkušebním běhu a do modelu jdou jako hotová čísla.
def remember(function):
    kept = {}

    def call(*args, **kwargs):
        key = tuple(int(a) if not isinstance(a, torch.Tensor) or a.dim() == 0 else tuple(int(n) for n in a.shape)
                    for a in args if not isinstance(a, bool))
        table = next(a for a in args if isinstance(a, torch.Tensor) and a.dim() > 0)
        key += (id(table),) if table.is_leaf and isinstance(table, torch.nn.Parameter) else ()
        if not torch.jit.is_tracing():
            kept[key] = function(*args, **kwargs).detach().clone()
        return kept[key]

    return call


from transformers.models.dinov2 import modeling_dinov2
from transformers.models.vitdet import modeling_vitdet

modeling_vitdet.get_rel_pos = remember(modeling_vitdet.get_rel_pos)


class Depth(torch.nn.Module):
    """Obraz 0-1 v RGB -> relativní převrácená vzdálenost, větší je blíž."""

    def __init__(self):
        super().__init__()
        self.net = AutoModelForDepthEstimation.from_pretrained("depth-anything/Depth-Anything-V2-Small-hf").eval()
        place = next(m for m in self.net.modules() if isinstance(m, modeling_dinov2.Dinov2Embeddings))
        place.interpolate_pos_encoding = remember(place.interpolate_pos_encoding)
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))

    def forward(self, image):
        return self.net(pixel_values=(image - self.mean) / self.std, return_dict=False)[0].unsqueeze(1)


class Matte(torch.nn.Module):
    """Obraz 0-1 v RGB a odhad (0 pozadí, 0,5 nejisté, 1 popředí) -> krytí 0-1."""

    def __init__(self):
        super().__init__()
        self.net = VitMatteForImageMatting.from_pretrained("hustvl/vitmatte-small-distinctions-646").eval()
        place = next(m for m in self.net.modules() if isinstance(m, modeling_vitdet.VitDetEmbeddings))
        place.get_absolute_positions = remember(place.get_absolute_positions)

    def forward(self, image, trimap):
        return self.net(pixel_values=torch.cat([image * 2 - 1, trimap], 1), return_dict=False)[0]


def convert(name, module, shapes, output):
    example = tuple(torch.rand(*s) for s in shapes.values())
    before = module.eval()(*example)  # zkušební běh naplní tabulky
    traced = torch.jit.trace(module, example, strict=False)
    print(name, "rozdíl po převodu:", float((traced(*example) - before).abs().max()))
    model = ct.convert(traced, inputs=[ct.TensorType(name=n, shape=s, dtype=np.float16) for n, s in shapes.items()],
                       outputs=[ct.TensorType(name=output, dtype=np.float16)],
                       minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16)
    # Osmibitové váhy zmenší aplikaci na polovinu, výstup se změní nepatrně.
    model = cto.linear_quantize_weights(model, cto.OptimizationConfig(
        global_config=cto.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=2048)))
    model.save(name + ".mlpackage")
    print(name, "hotovo")


if __name__ == "__main__":
    # Na šířku i na výšku. 4:3 je Open Gate, obraz 16:9 se do sítě na hloubku roztáhne: doplněný okraj ji mate.
    # Malá velikost je pro přehrávání, velká pro stojící snímek a export.
    depth = Depth()
    convert("HloubkaSirka", depth, {"image": (1, 3, 392, 518)}, "depth")
    convert("HloubkaVyska", depth, {"image": (1, 3, 518, 392)}, "depth")
    convert("HloubkaSirkaJemna", depth, {"image": (1, 3, 532, 700)}, "depth")
    convert("HloubkaVyskaJemna", depth, {"image": (1, 3, 700, 532)}, "depth")
    matte = Matte()
    convert("VlasySirka", matte, {"image": (1, 3, 768, 1024), "trimap": (1, 1, 768, 1024)}, "alpha")
    convert("VlasyVyska", matte, {"image": (1, 3, 1024, 768), "trimap": (1, 1, 1024, 768)}, "alpha")

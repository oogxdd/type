"""A small reader for binary FBX files (7.x): the node tree, with arrays decoded.

FBX's binary layout is documented by Blender's importer and others: a
27-byte header, then nested node records, each with typed properties.
Enough here to read meshes, blend shapes, materials and connections.
"""
import struct
import zlib

import numpy as np


class Node:
    __slots__ = ("name", "props", "children")

    def __init__(self, name, props, children):
        self.name, self.props, self.children = name, props, children

    def find(self, name):
        return next((c for c in self.children if c.name == name), None)

    def all(self, name):
        return [c for c in self.children if c.name == name]

    def value(self, name, default=None):
        child = self.find(name)
        return child.props[0] if child is not None and child.props else default

    def properties70(self):
        """`Properties70` as {name: values}."""
        table = self.find("Properties70")
        if table is None:
            return {}
        return {p.props[0]: p.props[4:] for p in table.all("P")}

    def __repr__(self):
        return f"Node({self.name!r}, {len(self.props)} props, {len(self.children)} children)"


_ARRAYS = {"f": np.float32, "d": np.float64, "l": np.int64, "i": np.int32, "b": np.bool_}


def _property(data, offset):
    kind = chr(data[offset])
    offset += 1
    if kind in _ARRAYS:
        length, encoding, size = struct.unpack_from("<III", data, offset)
        offset += 12
        raw = data[offset:offset + size]
        offset += size
        if encoding == 1:
            raw = zlib.decompress(raw)
        return np.frombuffer(raw, dtype=_ARRAYS[kind], count=length).copy(), offset
    if kind == "S" or kind == "R":
        (size,) = struct.unpack_from("<I", data, offset)
        offset += 4
        raw = bytes(data[offset:offset + size])
        return (raw.decode("utf-8", "replace") if kind == "S" else raw), offset + size
    fmt = {"Y": "<h", "C": "<?", "I": "<i", "F": "<f", "D": "<d", "L": "<q"}[kind]
    (value,) = struct.unpack_from(fmt, data, offset)
    return value, offset + struct.calcsize(fmt)


def _node(data, offset, wide):
    head = "<QQQB" if wide else "<IIIB"
    end, count, _, name_length = struct.unpack_from(head, data, offset)
    offset += struct.calcsize(head)
    if end == 0:
        return None, offset
    name = bytes(data[offset:offset + name_length]).decode("ascii")
    offset += name_length
    props = []
    for _ in range(count):
        value, offset = _property(data, offset)
        props.append(value)
    children = []
    while offset < end:
        child, offset = _node(data, offset, wide)
        if child is None:
            break
        children.append(child)
    return Node(name, props, children), end


def read(path):
    """The file's top-level nodes (FBXHeaderExtension, Objects, Connections…)."""
    data = memoryview(open(path, "rb").read())
    if bytes(data[:20]) != b"Kaydara FBX Binary  ":
        raise ValueError(f"{path}: not a binary FBX")
    (version,) = struct.unpack_from("<I", data, 23)
    wide = version >= 7500
    offset, nodes = 27, []
    while offset < len(data):
        node, offset = _node(data, offset, wide)
        if node is None:
            break
        nodes.append(node)
    return Node("root", [version], nodes)


def object_name(node):
    """'Head::Model' style names → 'Head'."""
    name = node.props[1] if len(node.props) > 1 else ""
    return name.split("\x00\x01")[0]

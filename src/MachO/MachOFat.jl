export MachOFatArch, MachOFatHeader, FatMachOHandle, FatMachOSlice, slices

abstract type MachOFatArchitecture end

@io struct MachOFatArch32 <: MachOFatArchitecture
    cputype::UInt32
    cpusubtype::UInt32
    offset::UInt32
    size::UInt32
    align::UInt32
end

@io struct MachOFatArch64 <: MachOFatArchitecture
    cputype::UInt32
    cpusubtype::UInt32
    offset::UInt64
    size::UInt64
    align::UInt32
    reserved::UInt32
end

struct MachOFatHeader{H <: ObjectHandle} <: MachOHeader{H}
    magic::UInt32
    archs::Vector{MachOFatArchitecture}
end

function StructIO.unpack(io::IO, T::Type{<:MachOFatHeader}, endian::Symbol)
    magic = read(io, UInt32)
    nfats = unpack(io, UInt32, endian)
    archtyp = macho_is64bit(magic) ? MachOFatArch64 : MachOFatArch32
    archs = Vector{archtyp}(undef, nfats)
    for i = 1:nfats
        archs[i] = unpack(io, archtyp, endian)
    end
    T(magic, archs)
end

function show(io::IO, header::MachOFatHeader)
    println(io, "MachOFatHeader Header")
    println(io, "  architectures: $(length(header.archs))")
end

struct FatMachOHandle{T <: IO} <: AbstractMachOHandle{T}
    # Backing IO and start point within the IOStream of this MachO object
    io::T
    start::Int64

    # The parsed-out header of the MachO object
    header::MachOFatHeader

    # The path of the file this was created with, if it exists
    path::String
end

function readmeta(io::IO,::Type{FatMachOHandle})
    start = position(io)
    header_type, endianness = readmeta(io, AbstractMachOHandle)
    (header_type <: MachOFatHeader) || throw(MagicMismatch("Binary is not fat"))

    # Unpack the header
    header = unpack(io, header_type, endianness)
    return FatMachOHandle(io, Int64(start), header, path(io))
end

# Iteration (over the Mach-O slices; `slices()` to iterate all slices)
keys(h::FatMachOHandle) = 1:length(h)
iterate(h::FatMachOHandle, idx=1) = idx > length(h) ? nothing : (h[idx], idx+1)
lastindex(h::FatMachOHandle) = lastindex(h.header.archs)
length(h::FatMachOHandle) = length(h.header.archs)
eltype(::Type{<:FatMachOHandle}) = MachOHandle
getindex(h::FatMachOHandle, idx) = readmeta(FatMachOSlice(h, idx, h.header.archs[idx]), MachOHandle)

"""
    FatMachOSlice

A slice of a universal (fat) file: the part of it built for one platform, as
listed in its header.  A slice holds a Mach-O file, or (in universal static
libraries) a static archive.  See `slices()`.
"""
struct FatMachOSlice{H <: FatMachOHandle}
    handle::H
    index::Int
    arch::MachOFatArchitecture
end

"""
    slices(fh::FatMachOHandle)

Return the slices of the universal (fat) file `fh`, in the order of its header.
Read a slice's contents with `readmeta(slice)`, which gives a `MachOHandle` or an
`ArchiveHandle`, or with `readmeta(slice, T)` to require a `T`.

Iterating `fh` itself (or indexing it) reads each slice as a `MachOHandle`.
"""
slices(fh::FatMachOHandle) = [FatMachOSlice(fh, idx, arch) for (idx, arch) in enumerate(fh.header.archs)]

"""
    Platform(s::FatMachOSlice)

Return the platform of the slice `s`, as its header entry gives it.
"""
function Platform(s::FatMachOSlice)
    arch = macho_cpu_to_arch(s.arch.cputype)
    if arch === nothing
        throw(ArgumentError("Slice $(s.index) has CPU type $(repr(s.arch.cputype)), which has no platform"))
    end
    return Platform(arch, "macos")
end

# The handle's IO, at the start of the slice's contents
function slice_io(s::FatMachOSlice)
    seek(s.handle.io, s.handle.start + s.arch.offset)
    return s.handle.io
end

function readmeta(s::FatMachOSlice, ::Type{MachOHandle})
    io = slice_io(s)
    if peek_bytes(io, 8) == b"!<arch>\n"
        throw(MagicMismatch("Slice $(s.index) is a static archive, read it with `readmeta(slices(fh)[$(s.index)])`"))
    end
    return only(readmeta(io, MachOHandle))
end

# The first `n` bytes at the position of `io`, which is left where it was
function peek_bytes(io::IO, n::Integer)
    start = position(io)
    data = read(io, n)
    seek(io, start)
    return data
end

function show(io::IO, s::FatMachOSlice)
    arch = something(macho_cpu_to_arch(s.arch.cputype), "CPU type $(repr(s.arch.cputype))")
    print(io, "MachO Fat Slice $(s.index) ($(arch), $(s.arch.size) bytes)")
end

function show(io::IO, oh::FatMachOHandle)
    print(io, "$(format_string(typeof(oh))) Fat Handle")
end

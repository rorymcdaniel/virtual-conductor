"""Read the master score and silence one dedicated staff in a disposable MSCZ."""
import json
import sys
from pathlib import Path
from xml.etree import ElementTree as ET
from zipfile import ZipFile, BadZipFile


def master(archive):
    manifest = ET.fromstring(archive.read("META-INF/container.xml"))
    roots = [entry.get("full-path", "") for entry in manifest.findall(".//rootfile")]
    names = [name for name in roots if name.endswith(".mscx") and "/" not in name]
    if len(names) != 1 or archive.namelist().count(names[0]) != 1:
        raise ValueError("Could not identify one master score in this MuseScore file.")
    document = ET.fromstring(archive.read(names[0]))
    score = document.find("Score")
    if score is None or not document.get("version", "").startswith("4."):
        raise ValueError("Open and save this score in MuseScore Studio 4 before importing.")
    return names[0], document, score


def roster(score, reference):
    parts = score.findall("Part")
    staves = score.findall("Staff")
    # Studio numbers master staves consecutively in Part order. An explicit
    # Staff ID in a declaration must agree with the corresponding score body.
    declared = [staff for part in parts for staff in part.findall("Staff")]
    if len(declared) != len(staves) or any(
        body.get("id") != str(i) or staff.get("id", str(i)) != str(i)
        for i, (staff, body) in enumerate(zip(declared, staves), 1)
    ):
        raise ValueError("Could not identify the staff to mute in the master score.")
    xml = ET.parse(reference)
    definitions = xml.findall("part-list/score-part")
    ids = [part.get("id") for part in definitions]
    if (len(parts) != len(ids) or not all(ids) or len(set(ids)) != len(ids)
            or ids != [part.get("id") for part in xml.findall("part")]):
        raise ValueError("Could not match the MuseScore parts to the exported reference.")
    choices = []
    offset = 0
    for index, (part, definition) in enumerate(zip(parts, definitions), 1):
        staffs = part.findall("Staff")
        if len(staffs) == 1:
            name = part.findtext("trackName") or definition.findtext("part-name") or f"Part {index}"
            choices.append(dict(name=name, number=index, staff=offset + 1,
                                referenceID=definition.get("id"), staffEID=staffs[0].findtext("eid"),
                                instrument=part.find("Instrument").get("id", "") if part.find("Instrument") is not None else ""))
        offset += len(staffs)
    if not choices:
        raise ValueError("Choose a score with a solo part written on one dedicated staff.")
    return choices


def run(snapshot, reference, arguments):
    with ZipFile(snapshot) as archive:
        root, document, score = master(archive)
        choices = roster(score, reference)
        if not arguments:
            print(json.dumps(choices))
            return
        staff_id, destination = arguments
        if not any(str(choice["staff"]) == staff_id for choice in choices):
            raise ValueError("The selected part does not identify one dedicated staff to mute.")
        staff = score.find(f"Staff[@id='{staff_id}']")
        # Mixer mute alone can leak the first attack before Studio applies it.
        # Suppress the events at their source, including grace notes and chords.
        for element in staff.iter():
            if element.tag in ("Note", "Harmony"):
                play = element.find("play")
                if play is None:
                    play = ET.SubElement(element, "play")
                play.text = "0"
        with ZipFile(destination, "w") as output:
            for entry in archive.infolist():
                data = ET.tostring(document, encoding="utf-8") if entry.filename == root else archive.read(entry)
                output.writestr(entry, data)


if __name__ == "__main__":
    try:
        run(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3:])
    except (OSError, KeyError, ValueError, ET.ParseError, BadZipFile) as error:
        sys.exit(f"Could not prepare the solo staff. {error}")

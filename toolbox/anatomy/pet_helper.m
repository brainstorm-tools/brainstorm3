function varargout = pet_helper(varargin)
% PET_HELPER: Helper functions for PET volumes
% 
% USAGE: 
%    - PET = pet_helper('ReadMetadata', PetFile, sMri) :
%        Curated PET metadata (sMri.Header.Pet) from the BIDS JSON sidecar (*_pet.json),
%        with a sMri.Header fallback
%    - [fwhm, src] = pet_helper('ScannerFwhm', PET)
%    - [fwhm, src] = pet_helper('ScannerFwhm', PET, defaultFwhm) :
%        Scanner PSF FWHM (mm) from the scanner model and reconstruction filter
%        in the PET metadata (fallback: defaultFwhm, 6 mm)
%    - [fwhm, src] = pet_helper('PsfFwhm', PET)
%    - [fwhm, src] = pet_helper('PsfFwhm', PET, fwhmScanner) :
%        Effective PSF FWHM (mm): scanner resolution (fwhmScanner, or stored at import)
%        and the smoothing recorded in PET.SmoothFwhm, added in quadrature

% @=============================================================================
% This function is part of the Brainstorm software:
% https://neuroimage.usc.edu/brainstorm
% 
% Copyright (c) University of Southern California & McGill University
% This software is distributed under the terms of the GNU General Public License
% as published by the Free Software Foundation. Further details on the GPLv3
% license can be found at http://www.gnu.org/copyleft/gpl.html.
% 
% FOR RESEARCH PURPOSES ONLY. THE SOFTWARE IS PROVIDED "AS IS," AND THE
% UNIVERSITY OF SOUTHERN CALIFORNIA AND ITS COLLABORATORS DO NOT MAKE ANY
% WARRANTY, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO WARRANTIES OF
% MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE, NOR DO THEY ASSUME ANY
% LIABILITY OR RESPONSIBILITY FOR THE USE OF THIS SOFTWARE.
%
% For more information type "brainstorm license" at command prompt.
% =============================================================================@
%
% Authors: Diellor Basha, 2026

eval(macro_method);
end


%% ===== READ PET METADATA =====
function PET = ReadMetadata(PetFile, sMri)
% Build the curated PET metadata struct (sMri.PET) for a PET volume.
%
% Unlike a structural MRI, a PET volume is uninterpretable without its tracer,
% frame/injection timing and scanner/recon context. This function captures that
% metadata into a single inspectable struct that every downstream PET step
% (temporal windowing, SUVR, surface projection, PVC) reads from. The primary
% source is the BIDS JSON sidecar next to PetFile (*_pet.json); if it is absent,
% a partial struct is derived from the sMRI header and loaded cube.
%
% This is a pure read/parse function: no database side effects.
%
% USAGE:  PET = pet_helper('ReadMetadata', PetFile, sMri)
%
% INPUTS:
%   PetFile : path to the PET volume being imported (e.g. *_pet.nii.gz). Its BIDS
%             JSON sidecar (*_pet.json) is looked up alongside it.
%   sMri    : (optional) loaded Brainstorm MRI struct. sMri.Cube is used for the
%             frame count and sMri.Header for the header fallback.
%
% OUTPUT:
%   PET : struct with fields .Source .Tracer .Injection .Frames .Decay .Scanner .Json
%         .Source         'bids-json' | 'nifti-header' | 'none'
%         .Tracer         .Name .Radionuclide .Units
%         .Injection      .InjectedRadioactivity .InjectedRadioactivityUnits .Mode
%                         .TimeZero .InjectionStart .ScanStart
%         .Frames         .TimesStart [1xN] .Duration [1xN] .N
%                         .MidTimes [1xN]          (derived)
%                         .CoverageMinPI [t0 t1]   (derived, minutes post-injection)
%         .Decay          .ImageDecayCorrected .ImageDecayCorrectionTime
%         .Scanner        .Manufacturer .Model .ReconMethod .ReconFilterType
%                         .ReconFilterSize .AttenuationCorrection
%         .Json           raw decoded JSON struct (verbatim); [] if header-only
%
% SEE ALSO: import_mri, ScannerFwhm

    if (nargin < 2)
        sMri = [];
    end
    % --- initialize PET metadata ---
    PET = struct();
    PET.Source    = 'none';
    PET.Tracer    = struct('Name',                      '', ...
                           'Radionuclide',              '', ...
                           'Units',                     '');
    PET.Injection = struct('InjectedRadioactivity',     [], ...
                           'InjectedRadioactivityUnits','', ...
                           'Mode',                      '', ...
                           'TimeZero',                  '', ...
                           'InjectionStart',            [], ...
                           'ScanStart',                 []);
    PET.Frames    = struct('TimesStart',                [], ...
                           'Duration',                  [], ...
                           'N',                         0, ...
                           'MidTimes',                  [], ...
                           'CoverageMinPI',             []);
    PET.Decay     = struct('ImageDecayCorrected',       [], ...
                           'ImageDecayCorrectionTime',  []);
    PET.Scanner   = struct('Manufacturer',              '', ...
                           'Model',                     '', ...
                           'ReconMethod',               '', ...
                           'ReconFilterType',           '', ...
                           'ReconFilterSize',           [], ...
                           'AttenuationCorrection',     '');
    PET.SmoothFwhm = [];   % Gaussian smoothing applied after import (see pet_helper('PsfFwhm'))
    PET.Json       = [];

    % ---- primary source: BIDS JSON sidecar ----
    jsonFile = local_find_sidecar(PetFile);
    if ~isempty(jsonFile)
        try
            J = bst_jsondecode(jsonFile);
        catch
            J = [];
        end
        if ~isempty(J)
            PET = local_from_json(PET, J);
            PET.Source = 'bids-json';
        end
    end

    % ---- fallback: header / loaded cube ----
    if strcmp(PET.Source, 'none')
        PET = local_from_header(PET, sMri);
    end

    % ---- derived frame fields ----
    PET = local_derive_frames(PET);

    % ----- resolve the scanner resolution ---
    % Falls back to 6 mm when the scanner is not identified.
    [PET.PsfFwhm, PET.PsfSource, PET.PsfKnown] = ScannerFwhm(PET);
end


%% ===== locate the BIDS JSON sidecar =====
function jsonFile = local_find_sidecar(PetFile)
    jsonFile = '';
    if isempty(PetFile) || iscell(PetFile)
        return;
    end
    [fPath, fBase, fExt] = bst_fileparts(PetFile);
    if strcmpi(fExt, '.gz')          % *.nii.gz -> strip the .nii too
        [~, fBase] = bst_fileparts(fBase);
    end
    if strncmp(fBase, '._', 2)       % macOS AppleDouble companion
        return;
    end
    cand = bst_fullfile(fPath, [fBase '.json']);
    if file_exist(cand)
        jsonFile = cand;
    end
end


%% ===== map BIDS JSON -> curated schema =====
function PET = local_from_json(PET, J)
    PET.Json = J;
    PET.Tracer.Name         = local_get(J, 'TracerName', '');
    PET.Tracer.Radionuclide = local_get(J, 'TracerRadionuclide', '');
    PET.Tracer.Units        = local_get(J, 'Units', '');

    PET.Injection.InjectedRadioactivity      = local_get(J, 'InjectedRadioactivity', []);
    PET.Injection.InjectedRadioactivityUnits = local_get(J, 'InjectedRadioactivityUnits', '');
    PET.Injection.Mode           = local_get(J, 'ModeOfAdministration', '');
    PET.Injection.TimeZero       = local_get(J, 'TimeZero', '');
    PET.Injection.InjectionStart = local_get(J, 'InjectionStart', []);
    PET.Injection.ScanStart      = local_get(J, 'ScanStart', []);

    PET.Frames.TimesStart = local_row(local_get(J, 'FrameTimesStart', []));
    PET.Frames.Duration   = local_row(local_get(J, 'FrameDuration', []));

    PET.Decay.ImageDecayCorrected      = local_get(J, 'ImageDecayCorrected', []);
    PET.Decay.ImageDecayCorrectionTime = local_get(J, 'ImageDecayCorrectionTime', []);

    PET.Scanner.Manufacturer          = local_get(J, 'Manufacturer', '');
    PET.Scanner.Model                 = local_get(J, 'ManufacturersModelName', '');
    PET.Scanner.ReconMethod           = local_get(J, 'ReconMethodName', '');
    PET.Scanner.ReconFilterType       = local_get(J, 'ReconFilterType', '');
    PET.Scanner.ReconFilterSize       = local_get(J, 'ReconFilterSize', []);
    PET.Scanner.AttenuationCorrection = local_get(J, 'AttenuationCorrection', '');
end


%% ===== header / cube fallback =====
function PET = local_from_header(PET, sMri)
    if isempty(sMri)
        return;   % Source stays 'none'
    end
    % Frame count from the loaded cube (most reliable indicator of N frames)
    if isfield(sMri, 'Cube') && ~isempty(sMri.Cube)
        PET.Frames.N = size(sMri.Cube, 4);
    end
    % Units, if the header carries them
    if isfield(sMri, 'Header') && ~isempty(sMri.Header)
        % NIfTI case
        if isfield(sMri.Header, 'nifti') && isfield(sMri.Header.nifti, 'intent_name') && ~isempty(sMri.Header.nifti.intent_name)
            PET.Tracer.Units = sMri.Header.nifti.intent_name;
            PET.Source = 'nifti-header';
        end
    end
end


%% ===== derived frame fields =====
function PET = local_derive_frames(PET)
    ts = PET.Frames.TimesStart;
    du = PET.Frames.Duration;
    if isempty(ts)
        return;
    end
    PET.Frames.N = numel(ts);
    if ~isempty(du) && (numel(du) == numel(ts))
        PET.Frames.MidTimes = ts + du / 2;
    end
    inj = PET.Injection.InjectionStart;
    if ~isempty(inj) && ~isempty(du) && (numel(du) == numel(ts))
        t0 = (min(ts)        - inj) / 60;    % minutes post-injection
        t1 = (max(ts + du)   - inj) / 60;
        PET.Frames.CoverageMinPI = [t0, t1];
    end
end


%% ===== getters =====
function v = local_get(J, name, def)
% Field value with default; BIDS 'n/a' sentinels map to the default.
    if isfield(J, name) && ~isempty(J.(name))
        v = J.(name);
        if ischar(v) && strcmpi(strtrim(v), 'n/a')
            v = def;
        end
    else
        v = def;
    end
end

function v = local_row(x)
% Coerce a JSON numeric array (column vector from jsondecode, or cell from the
% Brainstorm fallback decoder) into a double row vector.
    if iscell(x)
        x = cell2mat(x);
    end
    if isempty(x)
        v = [];
    else
        v = double(x(:)');
    end
end


%% ===== SCANNER RESOLUTION =====
function [fwhm, src, isKnown] = ScannerFwhm(PET, defaultFwhm)
% Estimate effective PET image resolution (PSF FWHM, mm) from metadata.
%
% BIDS PET (and the NIfTI header) carry NO explicit image-resolution / PSF field,
% so the FWHM is INFERRED from the scanner MODEL (a curated lookup of the published
% NEMA spatial resolution, matched on the words of the model name) combined with any applied
% reconstruction Gaussian post-filter (ReconFilterType / ReconFilterSize). When the
% scanner cannot be identified from the metadata, a generic fallback (~6 mm, typical
% clinical PET) is returned, and isKnown is false: callers must tell the user that the value
% is a generic default, not the resolution of their scanner.
%
% The lookup values are published NEMA resolutions (references in the table below) and
% are meant as sensible defaults; pass an explicit FWHM to pet_pvc to override.
% Smoothing applied after reconstruction is NOT included here: see PsfFwhm.
%
% USAGE:  [fwhm, src, isKnown] = pet_helper('ScannerFwhm', PET)
%         [fwhm, src, isKnown] = pet_helper('ScannerFwhm', PET, defaultFwhm)
%
% INPUT:
%   PET         : sMri.PET metadata struct (see ReadMetadata). May be [].
%   defaultFwhm : fallback FWHM in mm when the scanner is unknown (default 6).
%
% OUTPUT:
%   fwhm : estimated isotropic PSF FWHM in mm.
%   src     : human-readable provenance string (for logging / GUI).
%   isKnown : true if the scanner was identified, false if fwhm is the generic fallback.
%
% SEE ALSO: PsfFwhm, ReadMetadata, pet_pvc

    if (nargin < 2) || isempty(defaultFwhm), defaultFwhm = 6; end
    fwhm = defaultFwhm;
    src  = sprintf('fallback %.1f mm (scanner not identified)', defaultFwhm);
    isKnown = false;

    if isempty(PET) || ~isstruct(PET) || ~isfield(PET, 'Scanner')
        return;
    end
    model = local_str(local_getf(PET.Scanner, 'Model'));
    % Words of the model name (lower case, letters and digits), plus the whole name without
    % separators. A scanner matches when all the words of one of its keys are present as whole
    % words: "High-Resolution Research Tomograph (HRRT, CTI/Siemens)" matches {'hrrt'}, while a
    % short key cannot match inside another word (e.g. "mct" in "SuperMCT9000").
    words = regexp(lower(model), '[a-z0-9]+', 'match');
    words = [words, {lower(regexprep(model, '[^a-zA-Z0-9]', ''))}];

    % Curated scanner -> intrinsic resolution (mm): NEMA NU-2 transaxial spatial resolution
    % (FWHM at 1 cm from the centre of the field of view), from the published performance
    % evaluation of each system. The effective in-brain resolution of a reconstructed image
    % can be worse (reconstruction, motion); pass an explicit FWHM to override.
    %  - HRRT: de Jong et al. (2007), Phys Med Biol 52:1505-1526
    %  - Biograph Vision: van Sluis et al. (2019), J Nucl Med 60:1031-1036
    %  - Biograph mMR: Delso et al. (2011), J Nucl Med 52:1914-1922
    %  - Biograph mCT: Jakoby et al. (2011), Phys Med Biol 56:2375-2389
    %  - Discovery MI: Hsu et al. (2017), J Nucl Med 58:1511-1518
    %  - SIGNA PET/MR: Grant et al. (2016), Med Phys 43:2334-2343
    %  - Vereos: Zhang et al. (2018), EJNMMI Res 8:97
    % Keys: each key is a set of words that must all be present.
    tbl = { ...
        'HRRT',            {{'hrrt'}, {'high','resolution','research','tomograph'}, {'highresolutionresearchtomograph'}}, 2.5; ...
        'Biograph Vision', {{'biograph','vision'}, {'biographvision'}, {'biographvision600'}, {'biographvisionquadra'}}, 3.6; ...
        'Biograph mMR',    {{'mmr'}, {'biographmmr'}},                                                              4.3; ...
        'Biograph mCT',    {{'mct'}, {'biographmct'}, {'biograph128mct'}, {'biograph64mct'}, {'biographmctflow'}},  4.4; ...
        'Discovery MI',    {{'discovery','mi'}, {'discoverymi'}, {'discoverymidr'}},                               4.2; ...
        'SIGNA PET/MR',    {{'signa'}, {'signapetmr'}},                                                             4.4; ...
        'Vereos',          {{'vereos'}, {'vereospetct'}},                                                           4.0  ...
    };
    intr = []; label = '';
    if ~isempty(model)
        for i = 1:size(tbl,1)
            if any(cellfun(@(k) all(ismember(k, words)), tbl{i,2}))
                intr = tbl{i,3}; label = tbl{i,1}; break;
            end
        end
    end
    if isempty(intr)
        return;   % keep the fallback
    end

    fwhm = intr;
    src  = sprintf('%.1f mm (%s, model lookup)', intr, label);
    isKnown = true;

    % Combine with an applied reconstruction Gaussian post-filter, if present.
    ft = lower(local_str(local_getf(PET.Scanner, 'ReconFilterType')));
    fs = local_getf(PET.Scanner, 'ReconFilterSize');
    if isnumeric(fs) && isscalar(fs) && (fs > 0) && (~isempty(strfind(ft, 'gauss'))) %#ok<STREMP>
        fwhm = sqrt(intr^2 + double(fs)^2);
        src  = sprintf('%.1f mm (%s %.1fmm + %.1fmm recon Gaussian)', fwhm, label, intr, fs);
    end
    % Reconstruction with PSF modelling (resolution recovery, e.g. "OSEM-PSF", "TrueX"): the image
    % resolution can be finer than the NEMA value. The value is kept; the user is told.
    reconWords = regexp(lower(local_str(local_getf(PET.Scanner, 'ReconMethod'))), '[a-z0-9]+', 'match');
    if any(ismember({'psf', 'truex', 'sharpir'}, reconWords))
        src = [src ', PSF-modelling reconstruction: the effective resolution may be finer'];
    end
end


%% ===== helpers =====
function v = local_getf(s, f)
    if isstruct(s) && isfield(s, f), v = s.(f); else, v = []; end
end

function s = local_str(v)
    if ischar(v), s = v; elseif isempty(v), s = ''; else, s = num2str(v); end
end


%% ===== EFFECTIVE PSF =====
function [fwhm, src, isKnown] = PsfFwhm(PET, fwhmScanner)
% Effective PSF FWHM (mm) of a PET volume: scanner resolution + recorded smoothing.
%
% The scanner resolution is resolved once at import (ReadMetadata + ScannerFwhm) and
% stored as PET.PsfFwhm, so that it survives realignment, co-registration and reslicing. Any
% Gaussian smoothing applied afterwards (import "Apply smoothing", mri_realign FWHM, pet_process
% SmoothFWHM) is recorded in PET.SmoothFwhm and added in quadrature:
%
%     FWHM_eff = sqrt( FWHM_scanner^2 + sum_k FWHM_smooth(k)^2 )
%
% USAGE:  [fwhm, src, isKnown] = pet_helper('PsfFwhm', PET)
%         [fwhm, src, isKnown] = pet_helper('PsfFwhm', PET, fwhmScanner)
%
% INPUTS:
%   PET         : sMri.PET metadata struct (may be [] for volumes without metadata).
%   fwhmScanner : (optional) scanner FWHM in mm given by the user; overrides PET.PsfFwhm.
%                 The recorded smoothing is still added.
%
% OUTPUTS:
%   fwhm : effective isotropic PSF FWHM in mm.
%   src     : human-readable provenance string (for the history and the command window).
%   isKnown : false if the scanner resolution is the generic fallback (scanner not identified);
%             true if it was given by the user or found from the scanner model.
%
% SEE ALSO: ScannerFwhm, ReadMetadata, pet_pvc

    if (nargin < 2), fwhmScanner = []; end
    % Scanner resolution: user value > value found at import > lookup now. A value stored as
    % the fallback is looked up again, so that a scanner added to the lookup is used.
    isStored = isstruct(PET) && isfield(PET, 'PsfFwhm') && ~isempty(PET.PsfFwhm);
    if isStored
        if isfield(PET, 'PsfKnown') && ~isempty(PET.PsfKnown)
            isStoredKnown = logical(PET.PsfKnown);
        else
            isStoredKnown = ~(isfield(PET, 'PsfSource') && strncmp(PET.PsfSource, 'fallback', 8));
        end
    end
    if ~isempty(fwhmScanner)
        fwhm0 = double(fwhmScanner(1));
        src   = sprintf('%.1f mm (user)', fwhm0);
        isKnown = true;
    elseif isStored && isStoredKnown
        fwhm0 = double(PET.PsfFwhm(1));
        if isfield(PET, 'PsfSource') && ~isempty(PET.PsfSource)
            src = PET.PsfSource;
        else
            src = sprintf('%.1f mm (stored at import)', fwhm0);
        end
        isKnown = true;
    else
        [fwhm0, src, isKnown] = ScannerFwhm(PET);
    end
    % Recorded smoothing, added in quadrature
    fwhm = fwhm0;
    if isstruct(PET) && isfield(PET, 'SmoothFwhm') && ~isempty(PET.SmoothFwhm)
        sm = double(PET.SmoothFwhm(:));
        sm = sm(isfinite(sm) & (sm > 0));
        if ~isempty(sm)
            fwhm = sqrt(fwhm0^2 + sum(sm.^2));
            src  = sprintf('%.2f mm = sqrt(%.1f^2 + smoothing %s^2) [scanner: %s]', ...
                           fwhm, fwhm0, mat2str(sm'), src);
        end
    end
end

%% ===== DISPLAY METADATA =====
function DisplayStoredMetadata(PetFile)
    % Load only the PET metadata field (avoid loading the full 4D cube)
    warning('off', 'MATLAB:load:variableNotFound');
    w = load(file_fullpath(PetFile), 'Header');
    warning('on', 'MATLAB:load:variableNotFound');
    % No metadata available (e.g. imported before metadata capture was added)
    if ~isfield(w.Header, 'Pet') || isempty(w.Header.Pet) || ~isfield(w.Header.Pet, 'Source') || strcmp(w.Header.Pet.Source, 'none')
        java_dialog('msgbox', ['<HTML>No PET metadata is stored in this volume.<BR>' ...
            'It may have been imported before PET metadata capture was added,<BR>' ...
            'or no BIDS JSON / usable header was found at import.'], 'PET information');
        return
    end
    % HTML pane with the message
    InterfaceScaling = bst_get('InterfaceScaling');
    % Check that panel preferred size is taller than 600px
    MAX_HEIGHT = round(600 * InterfaceScaling / 100);
    jHtml = java_create('javax.swing.JEditorPane', 'Ljava.lang.String;Ljava.lang.String;', 'text/html', PetInfoHtml(w.Header.Pet));
    jHtml.setEditable(0);
    jHtml.setOpaque(0);
    prefSize = jHtml.getPreferredSize();
    % Scroll pane: fixed size, vertical scrolling only
    jScroll = java_create('javax.swing.JScrollPane', 'Ljava.awt.Component;', jHtml);
    jScroll.setVerticalScrollBarPolicy(javax.swing.ScrollPaneConstants.VERTICAL_SCROLLBAR_AS_NEEDED);
    jScroll.setBorder(javax.swing.BorderFactory.createEmptyBorder());
    jScroll.getViewport().setOpaque(0);
    jScroll.setOpaque(0);
    % Scroll pane: scrollbar only beyond MAX_HEIGHT
    if (prefSize.height > MAX_HEIGHT)
        sbWidth = jScroll.getVerticalScrollBar().getPreferredSize().width;
        jScroll.setPreferredSize(java.awt.Dimension(prefSize.width + sbWidth, MAX_HEIGHT));
    else
        jScroll.setPreferredSize(java.awt.Dimension(prefSize.width, prefSize.height));
    end
    % Option pane with the scroll pane as message
    optionPane = java_create('javax.swing.JOptionPane', 'Ljava.lang.Object;I', jScroll, javax.swing.JOptionPane.INFORMATION_MESSAGE);
    dialog = optionPane.createDialog(bst_get('BstFrame'), 'PET information');
    java_call(dialog, 'setModal',   'Z', 0);
    java_call(dialog, 'setVisible', 'Z', 1);
end

function str = PetInfoHtml(PET)

% Format a PET metadata struct as an HTML report for java_dialog('msgbox').
    nl = '<BR>';
    s = {'<HTML>'};
    s{end+1} = ['<B>Source:</B> ' petStr(PET.Source) nl];
    s{end+1} = ['<B>Tracer:</B> ' petStr(PET.Tracer.Name) ' (' petStr(PET.Tracer.Radionuclide) ...
                '), units: ' petStr(PET.Tracer.Units) nl];
    s{end+1} = ['<B>Injected:</B> ' petNum(PET.Injection.InjectedRadioactivity) ' ' ...
                petStr(PET.Injection.InjectedRadioactivityUnits) ', mode: ' petStr(PET.Injection.Mode) nl];
    s{end+1} = ['<B>TimeZero:</B> ' petStr(PET.Injection.TimeZero) ...
                ',&nbsp; ScanStart: ' petNum(PET.Injection.ScanStart) ' s' ...
                ',&nbsp; InjectionStart: ' petNum(PET.Injection.InjectionStart) ' s' nl];
    if ~isempty(PET.Frames.CoverageMinPI)
        s{end+1} = ['<B>Coverage:</B> ' petNum(PET.Frames.CoverageMinPI(1)) ' &ndash; ' ...
                    petNum(PET.Frames.CoverageMinPI(2)) ' min post-injection' nl];
    end
    s{end+1} = ['<B>Decay corrected:</B> ' petBool(PET.Decay.ImageDecayCorrected) nl];
    s{end+1} = ['<B>Scanner:</B> ' petStr(PET.Scanner.Manufacturer) ' ' petStr(PET.Scanner.Model) nl];
    s{end+1} = ['<B>Recon:</B> ' petStr(PET.Scanner.ReconMethod) ', filter: ' ...
                petStr(PET.Scanner.ReconFilterType) nl];
    s{end+1} = ['<B>Frames:</B> ' num2str(PET.Frames.N) nl];
    % Per-frame timing table
    ts = PET.Frames.TimesStart;
    du = PET.Frames.Duration;
    mt = PET.Frames.MidTimes;
    inj = PET.Injection.InjectionStart;
    if ~isempty(ts)
        s{end+1} = ['<TABLE BORDER=1 CELLPADDING=2><TR><TH>#</TH><TH>start (s)</TH>' ...
                    '<TH>dur (s)</TH><TH>mid (s)</TH><TH>min p.i.</TH></TR>'];
        for i = 1:numel(ts)
            d = ''; m = ''; pmin = '';
            if ~isempty(du) && (numel(du) >= i), d = petNum(du(i)); end
            if ~isempty(mt) && (numel(mt) >= i), m = petNum(mt(i)); end
            if ~isempty(mt) && (numel(mt) >= i) && ~isempty(inj), pmin = petNum((mt(i) - inj) / 60); end
            s{end+1} = ['<TR><TD>' num2str(i) '</TD><TD>' petNum(ts(i)) '</TD><TD>' d ...
                        '</TD><TD>' m '</TD><TD>' pmin '</TD></TR>'];
        end
        s{end+1} = '</TABLE>';
    end
    s{end+1} = '</HTML>';
    str = [s{:}];

    % Support functions
    function s = petStr(v)
        if isempty(v),       s = 'n/a';
        elseif ischar(v),    s = v;
        else,                s = num2str(v);
        end
    end

    function s = petNum(v)
        if isempty(v) || ~isnumeric(v), s = 'n/a';
        else,                           s = num2str(v);
        end
    end

    function s = petBool(v)
        if isempty(v),                  s = 'n/a';
        elseif islogical(v) || isnumeric(v)
            if v, s = 'yes'; else, s = 'no'; end
        elseif ischar(v),               s = v;
        else,                           s = 'n/a';
        end
    end

end

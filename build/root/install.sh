#!/bin/bash

# exit script if return code != 0
set -e

# app name from buildx arg, used in healthcheck to identify app and monitor correct process
APPNAME="${1}"
shift

# release tag name from buildx arg, stripped of build ver using string manipulation
RELEASETAG="${1}"
shift

# target arch from buildx arg
TARGETARCH="${1}"
shift

if [[ -z "${APPNAME}" ]]; then
	echo "[warn] App name from build arg is empty, exiting script..."
	exit 1
fi

if [[ -z "${RELEASETAG}" ]]; then
	echo "[warn] Release tag name from build arg is empty, exiting script..."
	exit 1
fi

if [[ -z "${TARGETARCH}" ]]; then
	echo "[warn] Target architecture name from build arg is empty, exiting script..."
	exit 1
fi

# write APPNAME and RELEASETAG to file to record the app name and release tag used to build the image
echo -e "export APPNAME=${APPNAME}\nexport IMAGE_RELEASE_TAG=${RELEASETAG}\n" >> '/etc/image-build-info'

# ensure we have the latest builds scripts
refresh.sh

# pacman packages
####

# call pacman db and package updater script
source upd.sh

# check arch as par2cmdline-turbo does not support arm64, thus use par2cmdline
if [[ "${TARGETARCH}" == "arm64" ]]; then
	par2cmdline="par2cmdline"
else
	par2cmdline=""
fi

# define pacman packages
pacman_packages="git python python-pyopenssl unrar unzip ${par2cmdline}"

# install compiled packages using pacman
if [[ -n "${pacman_packages}" ]]; then
	# arm64 currently targetting aor not archive, so we need to update the system first
	if [[ "${TARGETARCH}" == "arm64" ]]; then
		pacman -Syu --noconfirm
	fi
	pacman -S --needed $pacman_packages --noconfirm
fi

# aur packages
####

# check arch as par2cmdline-turbo does not support arm64
if [[ "${TARGETARCH}" == "arm64" ]]; then
	aur_packages=""
else
	# define aur packages
	aur_packages="par2cmdline-turbo"
fi

# call aur install script (arch user repo)
aur.sh --aur-package "${aur_packages}"

# github
####

install_path_sabnzbd="/usr/lib/sabnzbd/"

# download latest release from github for app, grabbing particular asset as source.zip does not include locale
github.sh --install-path "${install_path_sabnzbd}" --github-owner 'sabnzbd' --github-repo 'sabnzbd' --download-assets 'SABnzbd.*src.tar.gz' --strip-components '1' --query-type 'release'

install_path_nzbnotify="/usr/lib/nzbnotify/"

# download latest commit from master branch for app
github.sh --install-path "${install_path_nzbnotify}" --github-owner 'caronc' --github-repo 'nzb-notify' --query-type 'branch' --download-branch 'master'

install_path_7zip="/tmp/7zip.tar.xz"

# required as there is no arm64 package for 7zip at present 2025-04-13
if [[ "${TARGETARCH}" == "arm64" ]]; then
	download_assets='.*linux-arm64.tar.xz'
else
	download_assets='.*linux-x64.tar.xz'
fi

# download latest release from github for app, grabbing particular asset as source.zip does not include locale
github.sh --install-path "${install_path_7zip}" --github-owner 'ip7z' --github-repo '7zip' --download-assets "${download_assets}" --strip-components '1' --query-type 'release'

# extract archive
tar -xvf "${install_path_7zip}" -C /usr/bin/ --no-same-owner --no-same-permissions --wildcards --no-anchored '7zz*' && rm "${install_path_7zip}"

# hack as sabnzbd is looking for '7za' binary, 7zip git has '7zz' and '7zzs' binaries
ln -fs /usr/bin/7zz /usr/bin/7za

# python
####

virtualenv_path="${install_path_sabnzbd}/venv"

# use pip to install requirements for sabnzbd as defined in requirements.txt
python.sh --requirements-path "${install_path_sabnzbd}" --create-virtualenv 'yes' --virtualenv-path "${virtualenv_path}"

# use pip to install requirements for nzbnotify as defined in requirements.txt, create modules in sabnzbd virtualenv path
python.sh --requirements-path "${install_path_nzbnotify}" --create-virtualenv 'yes' --virtualenv-path "${virtualenv_path}"

# container perms
####

# define comma separated list of paths
install_paths="/usr/lib/sabnzbd,/usr/lib/nzbnotify,/home/nobody"

# split comma separated string into list for install paths
IFS=',' read -ra install_paths_list <<< "${install_paths}"

# process install paths in the list
for i in "${install_paths_list[@]}"; do

	# confirm path(s) exist, if not then exit
	if [[ ! -d "${i}" ]]; then
		echo "[crit] Path '${i}' does not exist, exiting build process..." ; exit 1
	fi

done

# convert comma separated string of install paths to space separated, required for chmod/chown processing
install_paths=$(echo "${install_paths}" | tr ',' ' ')

# set permissions for container during build - Do NOT double quote variable for install_paths otherwise this will wrap space separated paths as a single string
chmod -R 775 ${install_paths}

# In install.sh heredoc, replace the chown section:
cat <<EOF > /tmp/permissions_heredoc
install_paths="${install_paths}"
EOF

# replace permissions placeholder string with contents of file (here doc)
sed -i '/# PERMISSIONS_PLACEHOLDER/{
    s/# PERMISSIONS_PLACEHOLDER//g
    r /tmp/permissions_heredoc
}' /usr/bin/init.sh
rm /tmp/permissions_heredoc

# env vars
####

cat <<'EOF' > /tmp/envvars_heredoc

# source in utility functions, need process_env_var
source utils.sh

# Define environment variables to process
# Format: "VAR_NAME:DEFAULT_VALUE:REQUIRED:MASK"
env_vars=(
	"ENABLE_STARTUP_SCRIPTS:no:false:false"
	"STARTUP_SCRIPTS_MODE:wait:false:false"
)

# Process each environment variable
for env_var in "${env_vars[@]}"; do
	IFS=':' read -r var_name default_value required mask_value <<< "${env_var}"
	process_env_var "${var_name}" "${default_value}" "${required}" "${mask_value}"
done

export APPLICATION="sabnzbd"
EOF

# replace env vars placeholder string with contents of file (here doc)
sed -i '/# ENVVARS_PLACEHOLDER/{
    s/# ENVVARS_PLACEHOLDER//g
    r /tmp/envvars_heredoc
}' /usr/bin/init.sh
rm /tmp/envvars_heredoc

# cleanup
cleanup.sh

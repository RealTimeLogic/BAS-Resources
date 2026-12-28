#!/bin/bash
executables="zip"

for i in $executables; do
    if ! command -v $i &> /dev/null; then
        echo "$i not found in the path."
        exit 1
    fi
done

if [ -d "MakoBuild" ]; then rm -rf MakoBuild; fi

mkdir MakoBuild || exit 1
cd MakoBuild || exit 1

#We must also include hidden files/directories
shopt -s dotglob

cp -R ../../src/core/* . || exit 1
cp -R ../../src/mako/* . || exit 1

# OPCUA_ROOT builds supply both the module and its Lua files separately.
if [ -n "$OPCUA_ROOT" ]; then
    BA_ENABLE_LUA_OPCUA=2
fi
bash ../copy-opcua.sh "${BA_ENABLE_LUA_OPCUA:-1}" || exit 1

for required in .lua/acme/runtime.lua .lua/acme/dns.lua .lua/acme/http.lua .lua/acme/_server.lua; do
    if [ ! -f "$required" ]; then
        echo "Required ACME module $required was not packaged."
        exit 1
    fi
done

if [ -d "../../../lua-protobuf" ]; then
    echo "Including lua-protobuf and Sparkplug lib"
    cp ../../../lua-protobuf/protoc.lua .lua/ || exit 1
    cp ../../../lua-protobuf/serpent.lua .lua/ || exit 1
    cp ../../src/sparkplug/SparkplugB.lua ../../src/sparkplug/rtl-sparkplug.pb .lua/ || exit 1
else
    echo "../../../lua-protobuf not found; Not Including lua-protobuf and Sparkplug"
fi

if [ -d "../../../LPeg" ]; then
    echo "Including LPeg"
    cp ../../../LPeg/re.lua .lua/ || exit 1
else
    echo "../../../LPeg not found; Not Including LPeg"
fi

# Check if the MinifyMakoZip environment variable is set to 'yes' or 'no'
if [ "$MinifyMakoZip" = "yes" ]; then
    userResponse="y"
elif [ "$MinifyMakoZip" = "no" ]; then
    userResponse="n"
else
    # If MinifyMakoZip is not set or set to another value, ask the user
    read -p "Do you want to minify the JS and CSS files (requires Node and npm) (y/n)? " userResponse
fi
if [ "$userResponse" = "y" ]; then
   if ! command -v npm> /dev/null 2>&1; then
       echo "npm not found in the path. Skipping minification."
   else
    cd ..
    npm --prefix $(pwd) install --silent
    npm --prefix $(pwd) run minify-mako
    cd MakoBuild
   fi
fi

echo "Creating the zip file"
bash ../resource-zip.sh ../mako.zip no || exit 1
cd ..

echo "Done"

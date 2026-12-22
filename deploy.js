/**
 * Deploy ObscuraAntarcticaDAO to Arbitrum One via MetaMask WalletConnect.
 *
 * Usage:
 *   npm install
 *   forge build   # (or use existing out/ artifact)
 *   WC_PROJECT_ID=<your_reown_project_id> node deploy.js
 *
 * Then scan the QR in MetaMask (Arbitrum One / chain 42161) and approve.
 * No constructor arguments. No config file to edit.
 */
import { ethers } from "ethers";
import { EthereumProvider } from "@walletconnect/ethereum-provider";
import QRCode from "qrcode-terminal";
import QRCodeImage from "qrcode";
import fs from "fs";
import path from "path";
import { fileURLToPath } from "url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ARTIFACT = path.join(
  __dirname,
  "out/ObscuraAntarcticaDAO.sol/ObscuraAntarcticaDAO.json"
);
const CHAIN_ID = 42161;
const RPC = "https://arb1.arbitrum.io/rpc";
const EIP170_LIMIT = 24576;

function requireEnv(name) {
  const value = process.env[name];
  if (!value) {
    console.error(`Missing ${name}. Set it before running:`);
    console.error(`  WC_PROJECT_ID=<your_reown_project_id> node deploy.js`);
    process.exit(1);
  }
  return value;
}

function loadArtifact(artifactPath) {
  if (!fs.existsSync(artifactPath)) {
    console.error("Artifact not found. Run: forge build");
    console.error("Expected:", artifactPath);
    process.exit(1);
  }
  const artifact = JSON.parse(fs.readFileSync(artifactPath, "utf8"));
  // Support both Foundry (bytecode.object) and Hardhat (bytecode string) formats.
  const bytecode =
    typeof artifact.bytecode === "string" ? artifact.bytecode : artifact.bytecode?.object;
  const deployedBytecode =
    typeof artifact.deployedBytecode === "string"
      ? artifact.deployedBytecode
      : artifact.deployedBytecode?.object;
  const abi = artifact.abi;
  if (!bytecode || !abi) {
    console.error("Invalid artifact: missing bytecode/abi. Run: forge build");
    process.exit(1);
  }
  return { abi, bytecode, deployedBytecode: deployedBytecode || "0x" };
}

async function main() {
  const artifact = loadArtifact(ARTIFACT);
  const deployedSize = (artifact.deployedBytecode.length - 2) / 2;
  if (deployedSize > EIP170_LIMIT) {
    console.error(
      `Refusing to deploy: ${deployedSize} bytes exceeds EIP-170 ${EIP170_LIMIT}. Run: forge build --force`
    );
    process.exit(1);
  }

  console.log("=======================================================");
  console.log("Obscura Antarctica DAO - Arbitrum One Deploy");
  console.log("=======================================================");
  console.log("Bytecode:", deployedSize, "/", EIP170_LIMIT, "bytes");
  console.log("Constructor args: none (all values hardcoded in contract)");
  console.log("");
  console.log("Initializing WalletConnect for Arbitrum One (chain 42161)...");

  const wcProvider = await EthereumProvider.init({
    projectId: requireEnv("WC_PROJECT_ID"),
    chains: [CHAIN_ID],
    rpcMap: { [CHAIN_ID]: RPC },
    showQrModal: false,
    metadata: {
      name: "Obscura Antarctica DAO Deployment",
      description: "Deploy ObscuraAntarcticaDAO on Arbitrum One",
      url: "https://obscura.network",
      icons: ["https://avatars.githubusercontent.com/u/37784886"],
    },
  });

  wcProvider.on("display_uri", async (uri) => {
    console.log("\n==================================================================");
    console.log("SCAN THIS QR CODE IN METAMASK MOBILE (Arbitrum One / Chain ID 42161)");
    console.log("==================================================================\n");
    QRCode.generate(uri, { small: true }, (qr) => console.log(qr));
    const qrPath = path.join(__dirname, "deploy-qr.png");
    await QRCodeImage.toFile(qrPath, uri, { width: 512, margin: 2 });
    console.log("QR image saved to:", qrPath);
    console.log("\nDirect WalletConnect URI:\n" + uri + "\n");
  });

  console.log("Connecting to WalletConnect relay...");
  await wcProvider.connect();
  console.log("WalletConnect session established.");

  console.log("\nRequesting MetaMask account approval...");
  console.log("IMPORTANT: Make sure MetaMask is on ARBITRUM ONE (Chain ID 42161).");
  const accounts = await wcProvider.enable();
  console.log("Accounts:", accounts);

  const provider = new ethers.BrowserProvider(wcProvider, CHAIN_ID);
  const signer = await provider.getSigner();
  const deployer = await signer.getAddress();
  const network = await provider.getNetwork();
  const chainId = Number(network.chainId);
  console.log("Deployer:", deployer);
  console.log("Chain ID:", chainId, "(expected 42161)");
  if (chainId !== CHAIN_ID) {
    console.error("FATAL: wrong chain. Switch MetaMask to Arbitrum One (42161) and rerun.");
    await wcProvider.disconnect();
    process.exit(1);
  }

  const fee = await provider.getFeeData();
  const gasPrice = fee.gasPrice ?? fee.maxFeePerGas ?? 10000000n; // Arbitrum floor is low
  const factory = new ethers.ContractFactory(artifact.abi, artifact.bytecode, signer);
  const deployTx = await factory.getDeployTransaction();
  const gas = await provider.estimateGas({ ...deployTx, from: deployer });
  const costEth = ethers.formatEther(gas * gasPrice);

  console.log("\n--- deploy preview ---");
  console.log("  gas units :", gas.toString());
  console.log("  gas price :", ethers.formatUnits(gasPrice, "gwei"), "gwei");
  console.log("  est. cost :", costEth, "ETH");
  console.log("  contract  : ObscuraAntarcticaDAO (no constructor args)");
  console.log("\nSending deployment transaction (approve in MetaMask)...");

  const contract = await factory.deploy({ gasLimit: (gas * 120n) / 100n, gasPrice });
  const tx = contract.deploymentTransaction();
  console.log("Transaction hash:", tx.hash);
  console.log("Waiting for confirmation...");
  await contract.waitForDeployment();
  const address = await contract.getAddress();

  console.log("\n=======================================================");
  console.log("DEPLOYMENT SUCCESSFUL (Arbitrum One)");
  console.log("ObscuraAntarcticaDAO:", address);
  console.log("Arbiscan:            https://arbiscan.io/address/" + address);
  console.log("=======================================================\n");
  console.log("Hardcoded in contract:");
  console.log("  OBS token (vault):         0x57f77AeD5605Be539C055A56fB267D38d794Ec4A");
  console.log("  PQC WOTS verifier:         0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588");
  console.log("  Robot/Admin wallet:        0xaF570ce3b32D765b1236635B0f541a7487A1fB8e");
  console.log("  DAI (bonding curve):       0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1");
  console.log("  Unlock threshold:          5,000,000,000 DAI");
  console.log("\nNext (from Robot/Admin wallet 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e):");
  console.log("  1) setupRoomieRobotAndLock(pqcPublicKey, robotHardwareId, mcuAttestationHash)");
  console.log("  2) After MCU/Roomie hardware arrives: updateRobotInfo(...) with real PQC public key");
  console.log("  3) Verify verifyRobotSignature(...) / canExecuteProposal(...) as expected");
  console.log("  4) revokeUpdatePermission()  (IRREVERSIBLE - makes config immutable)");

  try {
    await wcProvider.disconnect();
  } catch {}
  process.exit(0);
}

main().catch((error) => {
  console.error("Deployment failed:", error?.message || error);
  process.exit(1);
});

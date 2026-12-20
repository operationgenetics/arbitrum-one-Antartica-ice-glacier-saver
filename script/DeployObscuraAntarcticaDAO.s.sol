// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/ObscuraAntarcticaDAO.sol";

/**
 * @notice Deployment script. NO constructor args, NO env vars required.
 * Deploy with MetaMask/WalletConnect by selecting this contract's file path.
 *
 * Foundry (optional): forge script script/DeployObscuraAntarcticaDAO.s.sol --rpc-url arbitrum_one --broadcast
 * Remix: compile src/ObscuraAntarcticaDAO.sol and deploy (no constructor inputs).
 */
contract DeployObscuraAntarcticaDAO {
    function run() external returns (ObscuraAntarcticaDAO dao) {
        dao = new ObscuraAntarcticaDAO();
    }
}
